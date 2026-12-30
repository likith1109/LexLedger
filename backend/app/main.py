import os
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from sqlalchemy.exc import DBAPIError
from .auth import router as auth_router
from .cases import router as cases_router
from .vault import router as vault_router
from .analysis_api import router as analysis_router
from .checks import check_connections
from .discovery import router as discovery_router
from .reporting import router as reporting_router

app = FastAPI(title="LexLedger", version="0.5.0",
              description="Phase 5: source-backed discovery, synthetic trained models and approved reporting.")
app.include_router(auth_router)
app.include_router(cases_router)
app.include_router(vault_router)
app.include_router(analysis_router)
app.include_router(discovery_router)
app.include_router(reporting_router)


@app.middleware('http')
async def request_security(request: Request, call_next):
    if request.url.path.startswith('/api/vault/uploads/'):
        size = request.headers.get('content-length','0')
        if not size.isdigit() or int(size)>21*1024*1024:
            return JSONResponse(status_code=413,content={'detail':'Upload request exceeds 21 MiB'})
    if request.url.path.startswith('/api/') and request.method not in ('GET','HEAD','OPTIONS'):
        origin = request.headers.get('origin')
        if request.headers.get('x-lexledger-request') != '1' or (origin and origin not in
            ('http://127.0.0.1:5173','http://localhost:5173','http://127.0.0.1:58000',*os.environ.get('LEXLEDGER_ALLOWED_ORIGINS','').split(','))):
            return JSONResponse(status_code=403, content={'detail': 'Cross-site request rejected'})
    response = await call_next(request)
    response.headers['Cache-Control'] = 'no-store'
    response.headers['X-Content-Type-Options'] = 'nosniff'
    response.headers['Referrer-Policy'] = 'same-origin'
    return response


@app.exception_handler(DBAPIError)
async def database_error(request, error):
    code = getattr(error.orig, 'pgcode', '')
    if code == '42501':
        return JSONResponse(status_code=403, content={'detail': 'Role or membership does not permit this action'})
    if code.startswith('23') or code.startswith('22'):
        return JSONResponse(status_code=409, content={'detail': 'Change rejected: check dates, status transition, tenure, duplicate values or payment balance'})
    return JSONResponse(status_code=503, content={'detail': 'Database operation unavailable'})


@app.get("/health/live")
def live():
    return {"status": "ok", "phase": "phase5"}


@app.get("/health/ready")
def ready():
    checks = check_connections()
    return JSONResponse(content=checks, status_code=200 if all(c["ok"] for c in checks.values()) else 503)
