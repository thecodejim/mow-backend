from dataclasses import dataclass
from typing import Any, Dict


# Use this from services when something is invalid in the domain but not a serializer/model validation error.


@dataclass
class ApplicationError(Exception):
    """
    Business/domain error raised from services.
    Will be translated to a 400 with a uniform payload.
    """

    message: str
    extra: Dict[str, Any] | None = None

    def __str__(self) -> str:  # nice for logs
        return self.message
