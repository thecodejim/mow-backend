from django.urls import path, include
from django.contrib import admin
from django.views.i18n import JavaScriptCatalog
from . import views

urlpatterns = [
    path('', views.dashboard, name='dashboard'),
    path('login/', views.login_view, name='login'),
    path('logout/', views.logout_view, name='logout'),
    path('dj-admin/', admin.site.urls),
    path('reports/', include('mow.apps.admin_portal.reports.urls')),
    path('routes/', include('mow.apps.admin_portal.routes.urls')),
    path('tasks/', include('mow.apps.admin_portal.tasks.urls')),
    path(
        'jsi18n/',
        JavaScriptCatalog.as_view(packages=['recurrence']),  # include recurrence’s messages
        name='javascript-catalog',
    ),
    path(
        'api/v1/',
        include(('mow.apps.admin_portal.api.v1.urls', 'admin_portal_api_v1'), namespace='admin_portal_api_v1'),
    ),
]
