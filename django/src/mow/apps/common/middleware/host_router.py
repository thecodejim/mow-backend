from typing import Optional

from django.utils.deprecation import MiddlewareMixin

import mow.env as env

PORTAL_HOSTS = {
    # host_without_port: urlconf_module_path
    env.PORTAL_DOMAIN: 'mow.apps.volunteer_portal.urls',
    env.ADMIN_DOMAIN: 'mow.apps.admin_portal.urls',
}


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
