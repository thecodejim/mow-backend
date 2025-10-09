from django.urls import path
from . import views

app_name = 'tasks'

urlpatterns = [
    path('', views.task_list_view, name='list'),
    path('create/', views.task_create_view, name='create'),
    path('<int:task_id>/edit/', views.task_edit_view, name='edit'),
    path('<int:task_id>/delete/', views.task_delete_view, name='delete'),
]
