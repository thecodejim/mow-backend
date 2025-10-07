from functools import wraps
from typing import Iterable
from django.contrib.auth.views import redirect_to_login
from django.http import HttpResponseForbidden


def role_required(*roles: Iterable[str], login_url: str = '/login/', forbid_on_mismatch: bool = True):
    """
    Thin, reusable gate:
      - Redirect anonymous users to login (preserves ?next).
      - 403 (or redirect) if authenticated but wrong role.
    """
    allowed = set(roles)

    def decorator(view_func):
        @wraps(view_func)
        def _wrapped(request, *args, **kwargs):
            user = request.user
            if not user.is_authenticated:
                return redirect_to_login(request.get_full_path(), login_url=login_url)

            if allowed and getattr(user, 'role', None) not in allowed:
                return (
                    HttpResponseForbidden('Forbidden')
                    if forbid_on_mismatch
                    else redirect_to_login('/', login_url=login_url)
                )

            return view_func(request, *args, **kwargs)

        return _wrapped

    return decorator
