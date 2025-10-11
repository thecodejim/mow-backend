from django.urls import path
from . import views

app_name = 'orders'

urlpatterns = [
    path('', views.order_list_view, name='list'),
    path('create/', views.order_create_view, name='create'),
    path('<int:order_id>/edit/', views.order_edit_view, name='edit'),
    path('<int:order_id>/delete/', views.order_delete_view, name='delete'),
]
