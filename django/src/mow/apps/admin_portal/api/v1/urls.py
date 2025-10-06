from django.urls import path
from drf_spectacular.views import SpectacularAPIView, SpectacularSwaggerView

from .auth_views import AdminTokenCreateView, AdminTokenRefreshView
from .views import AdminUserListApi

app_name = "admin_portal_api_v1"

urlpatterns = [
    path("auth/jwt/create/",  AdminTokenCreateView.as_view(), name="jwt-create"),
    path("auth/jwt/refresh/", AdminTokenRefreshView.as_view(), name="jwt-refresh"),

    path("users/", AdminUserListApi.as_view(), name="users-list"),

    path("schema/", SpectacularAPIView.as_view(
        urlconf="mow.apps.admin_portal.api.v1.urls"
    ), name="schema"),
    path("docs/", SpectacularSwaggerView.as_view(url_name="admin_portal_api_v1:schema"), name="docs"),
]
