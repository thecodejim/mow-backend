from rest_framework.permissions import AllowAny
from rest_framework_simplejwt.views import TokenObtainPairView, TokenRefreshView
from .permissions import IsVolunteerHost


class VolunteerTokenCreateView(TokenObtainPairView):
    permission_classes = (AllowAny, IsVolunteerHost)
    throttle_scope = 'auth'


class VolunteerTokenRefreshView(TokenRefreshView):
    permission_classes = (AllowAny, IsVolunteerHost)
    throttle_scope = 'auth'
