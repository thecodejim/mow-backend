from typing import Optional

from django.utils.deprecation import MiddlewareMixin

import mow.env as env

DOMAINS = {}
if env.PORTAL_DOMAIN:
    DOMAINS[env.PORTAL_DOMAIN.lower()] = 'mow.apps.volunteer_portal.urls'
if env.ADMIN_DOMAIN:
    DOMAINS[env.ADMIN_DOMAIN.lower()] = 'mow.apps.admin_portal.urls'
PORTAL_HOSTS = DOMAINS


class HostRouterMiddleware(MiddlewareMixin):
    """
    Switch URLConf based on the Host header.
    This lets each hostname have its own root url tree (/login, /dashboard, etc.).
    """

    # noinspection PyMethodMayBeStatic
    def process_request(self, request):
        host = (request.get_host() or '').split(':')[0].lower()
        urlconf: Optional[str] = PORTAL_HOSTS.get(host)
        if urlconf:
            request.urlconf = urlconf
