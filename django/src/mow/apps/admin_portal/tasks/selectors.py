from __future__ import annotations
from typing import Optional, Dict, Any
from datetime import datetime

from django.db.models import QuerySet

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
    from_dt: datetime | None = None
) -> list[datetime]:
    """
    Let the model figure out a sensible from_dt (midnight) when None.
    """
    return task.upcoming_occurrences(limit=limit, from_dt=from_dt)
