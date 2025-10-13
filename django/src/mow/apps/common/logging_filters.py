import logging
import re
from typing import Any

class RedactGoogleKeyFilter(logging.Filter):
    _patterns = [
        re.compile(r'([?&][^&]*key=)[^&]+', re.I),  # URL query params: ?key=... &api_key=...
        re.compile(r'(\b[a-z0-9_]*key=)[^\s&]+', re.I),  # bare fragments: api_key=..., myKey=...
        re.compile(r'(Authorization:\s*Bearer\s+)[^\s"]+', re.I),  # auth headers if logged
    ]

    def _redact(self, s: str) -> str:
        for pat in self._patterns:
            s = pat.sub(r'\1REDACTED', s)
        return s

    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(record.msg, str):
            record.msg = self._redact(record.msg)

        if record.args:
            try:
                if isinstance(record.args, dict):
                    new_args = {}
                    for k, v in record.args.items():
                        if isinstance(v, str):
                            new_args[k] = self._redact(v)
                        else:
                            new_args[k] = v
                    record.args = new_args
                elif isinstance(record.args, tuple):
                    record.args = tuple(self._redact(a) if isinstance(a, str) else a for a in record.args)
                # If it's some other type (e.g., mapping proxy), leave it alone
            except Exception:
                pass

        # Safe to redact string-valued extra fields
        for k, v in list(record.__dict__.items()):
            if isinstance(v, str):
                record.__dict__[k] = self._redact(v)

        return True