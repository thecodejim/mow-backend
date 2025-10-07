from rest_framework.permissions import AllowAny
from rest_framework_simplejwt.views import TokenObtainPairView, TokenRefreshView
from .permissions import IsAdminHost


class AdminTokenCreateView(TokenObtainPairView):
    permission_classes = (AllowAny, IsAdminHost)
    throttle_scope = 'auth'


class AdminTokenRefreshView(TokenRefreshView):
    permission_classes = (AllowAny, IsAdminHost)
    throttle_scope = 'auth'
