from django.core.exceptions import ValidationError
from django.contrib import messages
from django.shortcuts import render, redirect
from django.views.decorators.http import require_http_methods
from django.views.decorators.cache import never_cache

from mow.apps.accounts.models import User
from mow.apps.common.decorators import role_required
from mow.apps.accounts.services import user_login, user_logout
from mow.apps.accounts.selectors import user_list


@require_http_methods(['GET', 'POST'])
def login_view(request):
    # If already authenticated with correct role, go straight to dashboard
    if request.user.is_authenticated and request.user.is_admin_user:
        return redirect('/')

    if request.method == 'POST':
        username = request.POST.get('username', '').strip()
        password = request.POST.get('password', '')

        try:
            user_login(
                request=request,
                username=username,
                password=password,
                required_role=User.Role.ADMIN,
            )
            return redirect('/')
        except ValidationError as e:
            messages.error(request, str(e))

    return render(request, 'admin_portal/login.html')


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET'])
def dashboard(request):
    # Grab the first 8 users alphabetically; fetch only the fields we need
    users = user_list()[:8].only('id', 'username', 'email', 'role')
    context = {'recent_users': users}
    return render(request, 'admin_portal/dashboard.html', context)


@require_http_methods(['POST'])
def logout_view(request):
    user_logout(request=request)
    return redirect('/login/')
