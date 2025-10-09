from __future__ import annotations
from typing import Optional, Dict, Any, Iterable
from datetime import datetime

from django.db.models import QuerySet
from django.utils import timezone

from mow.apps.admin_portal.models import Task


def task_list(*, filters: Optional[Dict[str, Any]] = None) -> QuerySet[Task]:
    """
    Return tasks filtered/ordered per filters (thin, predictable).
    Supported filters: is_active, search, ordering
    """
    filters = filters or {}
    qs = Task.objects.all()

    is_active = filters.get("is_active")
    if is_active is not None:
        qs = qs.filter(is_active=bool(is_active))

    search = filters.get("search")
    if search:
        qs = qs.filter(name__icontains=search)

    ordering = filters.get("ordering", "name")
    return qs.order_by(ordering)


def task_get(*, task_id: int) -> Task:
    return Task.objects.get(pk=task_id)


def task_upcoming_occurrences(
    *,
    task: Task,
    limit: int = 10,
    from_dt: Optional[datetime] = None
) -> list[datetime]:
    """
    Thin selector that uses the model helper.
    """
    if from_dt is None:
        # Start from 'now' in local tz
        from_dt = timezone.localtime()
    return task.upcoming_occurrences(limit=limit, from_dt=from_dt)
