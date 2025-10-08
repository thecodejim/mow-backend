from django.urls import path

from . import views

urlpatterns = [
    path('', views.reports_list, name='reports_list'),
    path('users/', views.user_report, name='user_report'),
    path('users/pdf/', views.user_report_pdf, name='user_report_pdf'),
]
