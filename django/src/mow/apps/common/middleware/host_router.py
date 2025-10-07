from typing import Optional

from django.utils.deprecation import MiddlewareMixin

PORTAL_HOSTS = {
    # host_without_port: urlconf_module_path
    'portal.localhost': 'mow.apps.volunteer_portal.urls',  # TODO: pass in urls
    'admin.localhost': 'mow.apps.admin_portal.urls',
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
