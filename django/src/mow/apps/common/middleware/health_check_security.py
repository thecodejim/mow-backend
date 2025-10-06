from django.conf import settings
from django.http import HttpResponseForbidden
import ipaddress

class HealthCheckSecurityMiddleware:
    DEFAULT_INTERNAL_NETWORKS = [
        '127.0.0.1/32', '::1/128', '172.16.0.0/12'
    ]
    PROTECTED_PATHS = ['/health/', '/metrics', '/metrics/']

    def __init__(self, get_response):
        self.get_response = get_response
        self.allowed_networks = self._compile_allowed_networks()

    def __call__(self, request):
        if any(request.path.startswith(p) for p in self.PROTECTED_PATHS):
            client_ip = self._get_client_ip(request)
            if not self._is_ip_allowed(client_ip):
                token = request.headers.get('X-Health-Token', '')
                expected = getattr(settings, 'HEALTH_CHECK_TOKEN', None)
                if not (expected and token == expected):
                    return HttpResponseForbidden("Access denied")
        return self.get_response(request)

    def _compile_allowed_networks(self):
        nets = [ipaddress.ip_network(n, strict=False)
                for n in self.DEFAULT_INTERNAL_NETWORKS]
        for n in getattr(settings, 'HEALTH_CHECK_ALLOWED_NETWORKS', []):
            nets.append(ipaddress.ip_network(n, strict=False))
        return nets

    # noinspection PyMethodMayBeStatic
    def _get_client_ip(self, request):
        for header in ('HTTP_X_REAL_IP', 'HTTP_X_FORWARDED_FOR'):
            ip = request.META.get(header)
            if ip:
                return ip.split(',')[0].strip()
        return request.META.get('REMOTE_ADDR', '')

    def _is_ip_allowed(self, ip_str):
        if not ip_str:
            return False
        try:
            ip = ipaddress.ip_address(ip_str)
            return any(ip in net for net in self.allowed_networks)
        except ValueError:
            return False
