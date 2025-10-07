from rest_framework.permissions import BasePermission


class IsVolunteerRole(BasePermission):
    message = 'Volunteer role required.'

    def has_permission(self, request, view):
        u = request.user
        return bool(u and u.is_authenticated and getattr(u, 'is_volunteer', False))


class IsVolunteerHost(BasePermission):
    def has_permission(self, request, view):
        host = request.get_host().split(':', 1)[0].lower()
        return host.startswith('portal.') or host.startswith('volunteer.')
