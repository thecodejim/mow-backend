from django.urls import path
from . import views

urlpatterns = [
    path('', views.routes_list_view, name='routes_list'),
    path('new/', views.route_edit_view, name='route_new'),
    path('<int:route_id>/', views.route_detail_view, name='route_detail'),
    path('<int:route_id>/edit/', views.route_edit_view, name='route_edit'),
    path('<int:route_id>/delete/', views.route_edit_view, name='route_delete'),

    # Stops
    path('<int:route_id>/stops/new/', views.stop_edit_view, name='stop_new'),
    path('stops/<int:stop_id>/', views.stop_detail_view, name='stop_detail'),
    path('stops/<int:stop_id>/edit/', views.stop_edit_view, name='stop_edit'),

    # API endpoints
    path('api/geocode/', views.api_geocode, name='api_geocode'),
    path('<int:route_id>/api/optimize/', views.api_optimize_route, name='api_optimize_route'),
    path('<int:route_id>/api/reorder/', views.api_reorder_stops, name='api_reorder_stops'),
]
