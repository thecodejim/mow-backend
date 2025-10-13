from django.urls import path, include
from . import views

urlpatterns = [
    path('health/', include('health_check.urls')),
    path('', views.dashboard, name='dashboard'),
    path('login/', views.login_view, name='login'),
    path('logout/', views.logout_view, name='logout'),
    path(
        'api/v1/',
        include(
            ('mow.apps.volunteer_portal.api.v1.urls', 'volunteer_portal_api_v1'), namespace='volunteer_portal_api_v1'
        ),
    ),
]
