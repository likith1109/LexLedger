"""Document upload, exact-version access, custody history and integrity reports."""
import json
import re
from typing import Literal
from urllib.parse import quote
from uuid import UUID
from fastapi import APIRouter, Depends, File, Form, HTTPException, Request, UploadFile
from fastapi.responses import Response
from pydantic import Field, ValidationError, model_validator
from pymongo.errors import PyMongoError
from sqlalchemy import text
from .auth import COOKIE, Input, transaction
from .cases import CaseCreate
from . import vault_service as service
from .vault_storage import MAX_BYTES

router = APIRouter(prefix='/api', tags=['Document Vault'])


class UploadMetadata(Input):
    case_id: UUID | None = None
    doc_id: UUID | None = None
    new_case: CaseCreate | None = None
    title: str = Field(default='', max_length=200)
    doc_type: str = Field(default='order', min_length=1, max_length=100)
    privilege_level: Literal['standard','confidential','privileged'] = 'standard'
    expected_version: int | None = Field(default=None, ge=0)

    @model_validator(mode='after')
    def destination(self):
        if sum(value is not None for value in (self.case_id,self.doc_id,self.new_case)) != 1:
            raise ValueError('Choose exactly one existing case, logical document, or new case filing')
        if not self.doc_id and not self.title:
            raise ValueError('A new logical document needs a title')
        return self


def sniff(data):
    if data.startswith(b'%PDF-') and b'%%EOF' in data[-1024:]:
        return 'application/pdf'
    if data.startswith(b'\x89PNG\r\n\x1a\n'):
        return 'image/png'
    if data.startswith(b'\xff\xd8\xff') and data.endswith(b'\xff\xd9'):
        return 'image/jpeg'
    try:
        data.decode('utf-8')
        if b'\0' not in data:
            return 'text/plain'
    except UnicodeDecodeError:
        pass
    raise HTTPException(415, 'Supported formats: PDF, PNG, JPEG and UTF-8 text')


@router.post('/vault/uploads/{upload_id}', status_code=201)
def upload(upload_id: UUID, request: Request, metadata: str = Form(...), file: UploadFile = File(...), c=Depends(transaction)):
    try:
        model = UploadMetadata.model_validate_json(metadata)
    except (ValidationError, ValueError):
        raise HTTPException(422, 'Invalid document destination or metadata')
    data = file.file.read(MAX_BYTES + 1)
    if not data or len(data) > MAX_BYTES:
        raise HTTPException(413, 'Upload a nonempty file no larger than 20 MiB')
    filename = re.sub(r'[\x00-\x1f\x7f]', '', (file.filename or 'document').replace('\\','/').split('/')[-1])[:200] or 'document'
    try:
        return service.upload(request.cookies.get(COOKIE,''), upload_id, model.model_dump(mode='json'), data, sniff(data), filename)
    except PyMongoError:
        raise HTTPException(503, 'Document storage unavailable; retry with the same upload key')


@router.get('/documents/{id}')
def details(id: UUID, c=Depends(transaction)):
    doc = service.document(c, id)
    c.execute(text('SELECT auth.lock_document(:d)'), {'d': id})
    versions = service.versions(c, id)
    for version in versions:
        service.event(c,id,version['version'],'viewed',{'resource':'version_history'})
        version.pop('storage_key',None)
        version['stored'] = bool(version.pop('gridfs_id',None))
    return {**doc, 'versions': versions, 'jobs': c.scalar(text('SELECT auth.ocr_jobs(:d)'), {'d':id}),
            'can_upload': bool(c.scalar(text('SELECT auth.case_write(:c)'), {'c': doc['case_id']}))}


@router.get('/documents/{id}/versions/{version}/content')
def content(id: UUID, version: int, download: bool = False, c=Depends(transaction)):
    service.document(c,id)
    c.execute(text('SELECT auth.lock_document(:d)'), {'d': id})
    row = next((item for item in service.versions(c,id) if item['version']==version), None)
    if not row:
        raise HTTPException(404, 'Document version not found')
    try:
        data = service.read_checked(row)
    except Exception:
        raise HTTPException(409, 'File integrity check failed or stored bytes unavailable; run Verify Integrity')
    service.event(c,id,version,'downloaded' if download else 'viewed',{'resource':'file_bytes'})
    disposition = 'attachment' if download else 'inline'
    return Response(data, media_type=row['mime_type'], headers={
        'Content-Disposition': f"{disposition}; filename*=UTF-8''{quote(row['filename'] or 'document',safe='')}",
        'X-Content-SHA256': row['sha256'], 'Content-Security-Policy': "sandbox; default-src 'none'; frame-ancestors 'self'"})


@router.get('/documents/{id}/custody')
def custody(id: UUID, version: int | None = None, c=Depends(transaction)):
    service.document(c,id)
    c.execute(text('SELECT auth.lock_document(:d)'), {'d': id})
    versions = service.versions(c,id)
    selected = version or max((row['version'] for row in versions),default=0)
    if selected not in [row['version'] for row in versions]:
        raise HTTPException(404,'Document version not found')
    service.event(c,id,selected,'viewed',{'resource':'custody_history'})
    return [dict(row) for row in c.execute(text('SELECT * FROM custody_events WHERE doc_id=:d ORDER BY sequence_no'),{'d':id}).mappings()]


@router.post('/documents/{id}/verify')
def verify(id: UUID, c=Depends(transaction)):
    return service.verify(c,id)


@router.get('/integrity-reports/{id}')
def report(id: UUID, c=Depends(transaction)):
    row = c.execute(text('SELECT * FROM integrity_reports WHERE report_id=:id'),{'id':id}).mappings().first()
    if not row:
        raise HTTPException(404,'Report not found or access denied')
    body = json.loads(row['report_body'])
    for version in body['versions']:
        service.event(c,row['doc_id'],version['version'],'downloaded',{'resource':'integrity_report','report_id':str(id)})
    return Response(row['report_body'].encode(),media_type='application/json',headers={
        'Content-Disposition': f'attachment; filename="lexledger-integrity-{id}.json"', 'X-Report-SHA256':row['sha256']})
