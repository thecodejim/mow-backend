from django.conf import settings
from django.core.management.base import BaseCommand
from django.contrib.auth import get_user_model
from django.contrib.auth.tokens import default_token_generator
from django.utils.http import urlsafe_base64_encode
from django.utils.encoding import force_bytes
from django.core.mail import send_mail
from django.db import transaction

import mow.env as appenv

def _admin_origin() -> str:
    scheme = "https" if not settings.DEBUG else "http"
    domain = appenv.env('ADMIN_DOMAIN') #or appenv.env('DOMAIN_NAME')
    if domain:
        return f"{scheme}://{domain.rstrip('/')}"
    return "http://localhost:8000"

def _confirm_path(uidb64: str, token: str) -> str:
    # We included auth URLs at /accounts/, so we can rely on Django's default route pattern.
    return f"/accounts/reset/{uidb64}/{token}/"

def _format_timeout(seconds: int) -> str:
    # Convert seconds into hours and minutes, e.g. "1 hour 0 minutes", "2 hours 30 minutes"
    hours = seconds // 3600
    minutes = (seconds % 3600) // 60
    parts = []
    if hours:
        parts.append(f"{hours} hour{'s' if hours != 1 else ''}")
    if minutes or not parts:
        parts.append(f"{minutes} minute{'s' if minutes != 1 else ''}")
    return " and ".join(parts)

class Command(BaseCommand):
    help = "Create the first admin (if none exist) with an unusable password and provide a one-time password set link."

    def add_arguments(self, parser):
        parser.add_argument("--username", default=None)
        parser.add_argument("--email", default=None)
        parser.add_argument("--role", default=None)
        parser.add_argument("--print-only", action="store_true",
                            help="Force printing the link (overrides email). Useful in dev.")

    @transaction.atomic
    def handle(self, *args, **opts):
        User = get_user_model()

        # Idempotent: skip if any superuser exists
        if User.objects.filter(is_superuser=True).exists():
            self.stdout.write(self.style.NOTICE("[bootstrap_admin] Superuser already exists; skipping."))
            return

        username = opts["username"] or appenv.env('ADMIN_USERNAME', default='admin')
        email = opts["email"] or appenv.env('ADMIN_EMAIL', default='admin@localhost')
        role_value = (opts["role"] or appenv.env('ADMIN_ROLE', default='ADMIN')).upper()

        if not email:
            self.stderr.write(self.style.ERROR("ADMIN_EMAIL is required (env or --email)."))
            return

        user, _ = User.objects.get_or_create(
            email=email,
            defaults={
                "username": username,
                "is_staff": True,
                "is_superuser": True,
                "role": getattr(User.Role, role_value, getattr(User.Role, "ADMIN", "ADMIN")),
            },
        )

        # Ensure flags + unusable password
        changed = False

        # Set staff and superuser flags
        if not user.is_staff:
            user.is_staff = True
            changed = True

        if not user.is_superuser:
            user.is_superuser = True
            changed = True

        # Set role with fallback to ADMIN
        desired_role = getattr(User.Role, role_value, User.Role.ADMIN)
        if getattr(user, "role", None) != desired_role:
            user.role = desired_role
            changed = True

        # Always set unusable password
        user.set_unusable_password()
        changed = True

        # Save if any changes were made
        if changed:
            user.save()

        # Build one-time link
        uidb64 = urlsafe_base64_encode(force_bytes(user.pk))
        token = default_token_generator.make_token(user)
        link = f"{_admin_origin()}{_confirm_path(uidb64, token)}"

        # DEV: print; PROD: email (unless --print-only)
        if settings.DEBUG or opts["print_only"]:
            msg = f"[bootstrap_admin] First admin link (dev): {link}"
            self.stdout.write(self.style.SUCCESS(msg))
        else:
            subject = "Set your admin password"
            timeout_readable = _format_timeout(settings.PASSWORD_RESET_TIMEOUT)
            message = (
                "An initial admin account was created for this deployment.\n\n"
                f"Set your password using this one-time link (expires in {timeout_readable}):\n"
                f"{link}\n"
            )
            send_mail(
                subject=subject,
                message=message,
                from_email=appenv.env('DEFAULT_FROM_EMAIL', default='no-reply@localhost'),
                recipient_list=[email],
                fail_silently=False,
            )
            self.stdout.write(self.style.SUCCESS(f"[bootstrap_admin] Email sent to {email}."))
