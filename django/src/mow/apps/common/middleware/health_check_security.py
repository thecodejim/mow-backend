from django.http import HttpResponseForbidden

import mow.env as appenv


class HealthCheckSecurityMiddleware:
    PROTECTED_PATHS = ('/health/', '/metrics', '/metrics/')

    def __init__(self, get_response):
        self.get_response = get_response
        self.expected_token = appenv.get_str('HEALTH_CHECK_TOKEN', default='')

    def __call__(self, request):
        if request.path.startswith(self.PROTECTED_PATHS):
            # If no token is configured in settings, deny access to be safe.
            if not self.expected_token:
                return HttpResponseForbidden('Access denied: Security token not configured.')

            provided_token = request.headers.get('X-Health-Token', '')

            if provided_token != self.expected_token:
                return HttpResponseForbidden('Access denied: Invalid or missing token.')

        return self.get_response(request)
