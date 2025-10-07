from django.shortcuts import render
from django.views.decorators.http import require_http_methods
from django.views.decorators.cache import never_cache
from django.http import HttpResponse

from mow.apps.accounts.models import User
from mow.apps.common.decorators import role_required
from mow.apps.accounts.selectors import user_list
from mow.apps.admin_portal.reports.services import user_report_generate_pdf


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET'])
def reports_list(request):
    """Display list of available reports."""
    return render(request, 'admin_portal/reports/reports_list.html')


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET'])
def user_report(request):
    """Display the user report."""
    users = user_list().order_by('username')
    context = {'users': users}
    return render(request, 'admin_portal/reports/user_report.html', context)


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET'])
def user_report_pdf(request):
    """Generate and download PDF of user report."""
    users = list(user_list().order_by('username'))

    pdf_file = user_report_generate_pdf(users=users)

    response = HttpResponse(pdf_file.read(), content_type='application/pdf')
    response['Content-Disposition'] = 'attachment; filename="user_report.pdf"'

    return response
