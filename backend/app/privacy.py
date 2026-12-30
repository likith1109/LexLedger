"""Conservative display redaction; not a claim of complete legal PII anonymization."""
import re

def redact(value,restricted):
    if not restricted:return value
    value=re.sub(r'[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}', '[email redacted]',value)
    value=re.sub(r'(?<!\w)(?:\+?91[ -]?)?(?:\d[ -]?){9,11}\d(?!\w)','[number redacted]',value)
    value=re.sub(r'(?im)\b(Party|Client|Judge|Advocate)\s*:\s*[^\n]+',r'\1: [name redacted]',value)
    return value

def redact_analysis(payload):
    # This is a newly read Mongo payload, not a shared cache or the immutable stored authority.
    for page in payload['pages']:
        page['text']=redact(page['text'],True)
        for field in ('entities','clauses','risk_flags'):
            for item in page.get(field,[]):
                for key in ('excerpt','value'):
                    if isinstance(item.get(key),str):item[key]='[name redacted]' if field=='entities' and key=='value' else redact(item[key],True)
    for candidate in payload.get('candidates',[]):candidate['excerpt']=redact(candidate['excerpt'],True)
    return payload
