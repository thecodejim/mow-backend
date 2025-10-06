from django.urls import path
from drf_spectacular.views import SpectacularAPIView, SpectacularSwaggerView

from .auth_views import VolunteerTokenCreateView, VolunteerTokenRefreshView

app_name = "volunteer_portal_api_v1"

urlpatterns = [
    path("auth/jwt/create/",  VolunteerTokenCreateView.as_view(), name="jwt-create"),
    path("auth/jwt/refresh/", VolunteerTokenRefreshView.as_view(),   name="jwt-refresh"),

    path("schema/", SpectacularAPIView.as_view(
        urlconf="mow.apps.volunteer_portal.api.v1.urls"
    ), name="schema"),
    path("docs/", SpectacularSwaggerView.as_view(url_name="volunteer_portal_api_v1:schema"), name="docs"),
]
