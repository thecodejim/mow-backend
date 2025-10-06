from __future__ import annotations

from django.contrib.auth import authenticate, login, logout
from django.core.exceptions import ValidationError
from django.db import transaction
from django.utils.translation import gettext as _

from mow.apps.accounts.models import User
from . import telemetry


@transaction.atomic
def user_create(*, username: str, password: str, email: str = "", role: str) -> User:
    """
    Business logic for creating a user.

    Emits:
      - Span: accounts.user_create
      - Counter: mow.accounts.user_created{role}
    """
    attrs = {
        "mow.user.role": str(role),  # non-PII
    }

    with telemetry.start_span("accounts.user_create", attributes=attrs):
        telemetry.apply_baggage_to_span()

        user = User(username=username, email=email, role=role)
        try:
            user.full_clean()
            user.set_password(password)
            user.save()
        except Exception as exc:
            telemetry.record_error(exc, "User creation failed")
            raise

        telemetry.user_create_counter.add(1, attributes={"mow.user.role": str(role)})
        telemetry.set_status_ok()
        return user


def user_login(
    *,
    request,
    username: str,
    password: str,
    required_role: User.Role,
) -> User:
    """
    Authenticate & log in. Optionally enforce a specific role.

    Emits:
      - Span: accounts.user_login
      - Counters: attempts / successes / failures{reason}
      - Histogram: duration (ms)
    """
    ident = username.strip()
    if not ident or not password:
        telemetry.auth_login_attempts.add(1, attributes={"mow.auth.ident_type": "empty"})
        telemetry.auth_login_failures.add(1, attributes={"reason": "empty_credentials"})
        raise ValidationError(_("Invalid credentials."))

    ident_is_email = "@" in ident
    ident_attr = "email" if ident_is_email else "username"

    span_attrs = {
        "mow.auth.required_role": str(required_role) if required_role else "",
        "mow.auth.ident_type": ident_attr,
        # Low-cardinality request metadata (non-PII)
        "http.client_ip": request.META.get("REMOTE_ADDR", "unknown"),
        "http.user_agent": request.META.get("HTTP_USER_AGENT", "unknown"),
    }

    hist_attrs = {
        "mow.auth.ident_type": ident_attr,
        "mow.auth.required_role_set": bool(required_role),
    }

    with telemetry.start_span("accounts.user_login", attributes=span_attrs):
        telemetry.apply_baggage_to_span()
        telemetry.auth_login_attempts.add(1, attributes={"mow.auth.ident_type": ident_attr})

        # Record end-to-end latency even on exceptions
        with telemetry.record_latency(telemetry.auth_login_latency_ms, attributes=hist_attrs):
            try:
                user = authenticate(request, username=username, password=password)
                if user is None:
                    telemetry.auth_login_failures.add(1, attributes={"reason": "invalid_credentials"})
                    raise ValidationError(_("Invalid credentials."))

                assert isinstance(user, User)

                if required_role and getattr(user, "role", None) != required_role:
                    telemetry.auth_login_failures.add(1, attributes={"reason": "wrong_portal"})
                    raise ValidationError(_("Please sign in on the correct portal."))

                with transaction.atomic():
                    login(request, user)

                role_str = str(getattr(user, "role", "unknown"))
                telemetry.auth_login_successes.add(1, attributes={"mow.user.role": role_str})
                telemetry.set_attrs({"mow.user.role": role_str})  # attach to current span
                telemetry.set_status_ok()
                return user

            except ValidationError as ve:
                telemetry.record_error(ve, "Login validation failed")
                raise

            except Exception as unexpected:
                telemetry.auth_login_failures.add(1, attributes={"reason": "exception"})
                telemetry.record_error(unexpected, "Login raised an unexpected exception")
                raise


def user_logout(*, request) -> None:
    """
    Logout wrapper for symmetry and testability.

    Emits:
      - Span: accounts.user_logout
    """
    with telemetry.start_span("accounts.user_logout"):
        telemetry.apply_baggage_to_span()
        try:
            logout(request)
            telemetry.set_status_ok()
        except Exception as exc:
            telemetry.record_error(exc, "Logout failed")
            raise
