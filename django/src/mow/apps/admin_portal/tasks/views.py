from __future__ import annotations

from django.contrib import messages
from django.shortcuts import render, redirect, get_object_or_404
from django.views.decorators.http import require_http_methods
from django.views.decorators.cache import never_cache

from django.utils import timezone

from mow.apps.accounts.models import User
from mow.apps.common.decorators import role_required

from .forms import TaskForm
from .selectors import task_list, task_upcoming_occurrences, task_month_calendar
from .services import task_create, task_update, task_delete


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET'])
def task_list_view(request):
    filters = {
        'search': request.GET.get('q', '').strip() or None,
        'is_active': request.GET.get('active', None),
    }
    tasks = task_list(filters=filters)
    context = {'tasks': tasks}
    return render(request, 'admin_portal/tasks/task_list.html', context)


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET', 'POST'])
def task_create_view(request):
    if request.method == 'POST':
        form = TaskForm(request.POST)
        if form.is_valid():
            task = task_create(
                name=form.cleaned_data['name'],
                description=form.cleaned_data['description'],
                start_date=form.cleaned_data['start_date'],
                end_date=form.cleaned_data['end_date'],
                recurrence=form.cleaned_data['recurrence'],
                is_active=form.cleaned_data['is_active'],
            )
            messages.success(request, 'Task created.')
            return redirect('tasks:list')
    else:
        form = TaskForm()

    return render(request, 'admin_portal/tasks/task_form.html', {'form': form, 'mode': 'create'})


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET', 'POST'])
def task_edit_view(request, task_id: int):
    task = get_object_or_404(task_list().model, pk=task_id)
    if request.method == 'POST':
        form = TaskForm(request.POST, instance=task)
        if form.is_valid():
            task_update(
                task=task,
                name=form.cleaned_data['name'],
                description=form.cleaned_data['description'],
                start_date=form.cleaned_data['start_date'],
                end_date=form.cleaned_data['end_date'],
                recurrence=form.cleaned_data['recurrence'],
                is_active=form.cleaned_data['is_active'],
            )
            messages.success(request, 'Task updated.')
            return redirect('tasks:list')
    else:
        form = TaskForm(instance=task)

    # Show a quick preview of next 10 dates
    upcoming = task_upcoming_occurrences(task=task, limit=10)

    # Parse desired month/year from query params; default to today
    try:
        q_year = int(request.GET.get('year')) if request.GET.get('year') else None
        q_month = int(request.GET.get('month')) if request.GET.get('month') else None
    except ValueError:
        q_year = q_month = None

    today = timezone.localdate()
    year = q_year or today.year
    month = q_month or today.month

    cal = task_month_calendar(task=task, year=year, month=month)

    return render(
        request,
        'admin_portal/tasks/task_form.html',
        {
            'form': form,
            'mode': 'edit',
            'task': task,
            'upcoming': upcoming,
            'calendar': cal,  # ← pass to template
        },
    )


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['POST'])
def task_delete_view(request, task_id: int):
    task = get_object_or_404(task_list().model, pk=task_id)
    task_delete(task=task)
    messages.success(request, 'Task deleted.')
    return redirect('tasks:list')
