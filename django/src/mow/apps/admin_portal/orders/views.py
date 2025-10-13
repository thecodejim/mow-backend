from __future__ import annotations

from django.contrib import messages
from django.shortcuts import render, redirect, get_object_or_404
from django.views.decorators.http import require_http_methods
from django.views.decorators.cache import never_cache

from django.utils import timezone

from mow.apps.accounts.models import User
from mow.apps.common.decorators import role_required

from .forms import OrderForm
from .selectors import order_list, order_upcoming_occurrences, order_month_calendar
from .services import order_create, order_update, order_delete


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET'])
def order_list_view(request):
    filters = {
        'search': request.GET.get('q', '').strip() or None,
        'is_active': request.GET.get('active', None),
    }
    orders = order_list(filters=filters)
    context = {'orders': orders}
    return render(request, 'admin_portal/orders/order_list.html', context)


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET', 'POST'])
def order_create_view(request):
    if request.method == 'POST':
        form = OrderForm(request.POST)
        if form.is_valid():
            order_create(
                name=form.cleaned_data['name'],
                description=form.cleaned_data['description'],
                start_date=form.cleaned_data['start_date'],
                end_date=form.cleaned_data['end_date'],
                recurrence=form.cleaned_data['recurrence'],
                is_active=form.cleaned_data['is_active'],
            )
            messages.success(request, 'Order created.')
            return redirect('orders:list')
    else:
        form = OrderForm()

    # Provide defaults so the template conditionals don't trigger failed lookups
    context = {
        'form': form,
        'mode': 'create',
        'upcoming': [],
        'calendar': None,
    }
    return render(request, 'admin_portal/orders/order_form.html', context)


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET', 'POST'])
def order_edit_view(request, order_id: int):
    order = get_object_or_404(order_list().model, pk=order_id)
    if request.method == 'POST':
        form = OrderForm(request.POST, instance=order)
        if form.is_valid():
            order_update(
                order=order,
                name=form.cleaned_data['name'],
                description=form.cleaned_data['description'],
                start_date=form.cleaned_data['start_date'],
                end_date=form.cleaned_data['end_date'],
                recurrence=form.cleaned_data['recurrence'],
                is_active=form.cleaned_data['is_active'],
            )
            messages.success(request, 'Order updated.')
            return redirect('orders:list')
    else:
        form = OrderForm(instance=order)

    # Show a quick preview of next 10 dates
    upcoming = order_upcoming_occurrences(order=order, limit=10)

    # Parse desired month/year from query params; default to today
    try:
        q_year = int(request.GET.get('year')) if request.GET.get('year') else None
        q_month = int(request.GET.get('month')) if request.GET.get('month') else None
    except ValueError:
        q_year = q_month = None

    today = timezone.localdate()
    year = q_year or today.year
    month = q_month or today.month

    cal = order_month_calendar(order=order, year=year, month=month)

    return render(
        request,
        'admin_portal/orders/order_form.html',
        {
            'form': form,
            'mode': 'edit',
            'order': order,
            'upcoming': upcoming,
            'calendar': cal,  # ← pass to template
        },
    )


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['POST'])
def order_delete_view(request, order_id: int):
    order = get_object_or_404(order_list().model, pk=order_id)
    order_delete(order=order)
    messages.success(request, 'Order deleted.')
    return redirect('orders:list')
