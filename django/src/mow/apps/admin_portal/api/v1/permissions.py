from rest_framework.permissions import BasePermission


class IsAdminRole(BasePermission):
    message = 'Admin role required.'

    def has_permission(self, request, view):
        u = request.user
        return bool(u and u.is_authenticated and getattr(u, 'is_admin_user', False))


class IsAdminHost(BasePermission):
    def has_permission(self, request, view):
        return request.get_host().split(':', 1)[0].startswith('admin.')
