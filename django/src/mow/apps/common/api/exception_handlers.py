from typing import Any

from django.core.exceptions import ValidationError as DjangoValidationError, PermissionDenied, ObjectDoesNotExist
from django.http import Http404

from rest_framework import exceptions
from rest_framework.response import Response
from rest_framework.serializers import as_serializer_error
from rest_framework.views import exception_handler

from mow.apps.common.exceptions import ApplicationError


def hacksoft_proposed_exception_handler(exc: Exception, ctx: dict[str, Any]):
    """
    Uniform error shape:

    {
      "message": "...",
      "extra": {...}  # optional; for ValidationError it's { "fields": ... }
    }

    Strategy:
    - Reuse DRF's default exception handler for known API exceptions
    - Normalize Django ValidationError to DRF ValidationError
    - Map Http404 / PermissionDenied / ObjectDoesNotExist to DRF equivalents
    - If it's ApplicationError, return 400 with message/extra
    - Keep unexpected exceptions unhandled (500) so they bubble up and get logged
    """
    # Normalize common Django exceptions to DRF equivalents
    if isinstance(exc, DjangoValidationError):
        exc = exceptions.ValidationError(as_serializer_error(exc))

    if isinstance(exc, Http404):
        exc = exceptions.NotFound()

    if isinstance(exc, PermissionDenied):
        exc = exceptions.PermissionDenied()

    if isinstance(exc, ObjectDoesNotExist):
        exc = exceptions.NotFound()

    # Let DRF handle APIException & friends
    response = exception_handler(exc, ctx)

    # If DRF didn’t handle it:
    if response is None:
        # Our domain error → 400 with uniform shape
        if isinstance(exc, ApplicationError):
            return Response(
                {"message": exc.message, "extra": exc.extra or {}},
                status=400,
            )
        # Anything else remains unhandled → 500 (good: surfaces real bugs)
        return response

    # At this point DRF produced a response.
    # Normalize payload into {message, extra}
    # DRF exceptions expose `.detail` which may be str / list / dict
    detail = getattr(exc, "detail", response.data)

    # Validation errors get a special shape with `fields`
    if isinstance(exc, exceptions.ValidationError):
        # detail might be a list/dict/str — pass through under extra.fields
        return Response(
            {"message": "Validation error", "extra": {"fields": detail}},
            status=response.status_code,
            headers=response.headers,
        )

    # Throttling, NotFound, PermissionDenied, etc.
    # Prefer string message; otherwise include the raw detail.
    if isinstance(detail, (list, dict)):
        message = "Error"
        extra = {"detail": detail}
    else:
        message = str(detail)
        extra = {}

    return Response(
        {"message": message, "extra": extra},
        status=response.status_code,
        headers=response.headers,
    )
