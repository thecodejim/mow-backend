from django.core.exceptions import ValidationError
from django.contrib import messages
from django.shortcuts import render, redirect
from django.views.decorators.http import require_http_methods
from django.views.decorators.cache import never_cache

from mow.apps.accounts.models import User
from mow.apps.common.decorators import role_required
from mow.apps.accounts.services import user_login, user_logout


@require_http_methods(['GET', 'POST'])
def login_view(request):
    # If already authenticated with correct role, go straight to dashboard
    if request.user.is_authenticated and request.user.is_volunteer:
        return redirect('/')

    if request.method == 'POST':
        username = request.POST.get('username', '').strip()
        password = request.POST.get('password', '')

        try:
            user_login(
                request=request,
                username=username,
                password=password,
                required_role=User.Role.VOLUNTEER,
            )
            return redirect('/')
        except ValidationError as e:
            messages.error(request, str(e))

    return render(request, 'volunteer_portal/login.html')


@never_cache
@role_required(User.Role.VOLUNTEER, login_url='/login/')
@require_http_methods(['GET'])
def dashboard(request):
    return render(request, 'volunteer_portal/dashboard.html')


@require_http_methods(['POST'])
def logout_view(request):
    user_logout(request=request)
    return redirect('/login/')
