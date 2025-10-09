from __future__ import annotations
from typing import Optional
from datetime import date

from django.db import transaction
from recurrence import Recurrence

from mow.apps.admin_portal.models import Task


@transaction.atomic
def task_create(
    *,
    name: str,
    start_date: date,
    description: str = '',
    recurrence: Optional[Recurrence] = None,
    end_date: Optional[date] = None,
    is_active: bool = True,
) -> Task:
    return Task.objects.create(
        name=name,
        description=description,
        start_date=start_date,
        end_date=end_date,
        recurrence=recurrence,  # ← pass the object from the form
        is_active=is_active,
    )


@transaction.atomic
def task_update(
    *,
    task: Task,
    name: Optional[str] = None,
    start_date: Optional[date] = None,
    description: Optional[str] = None,
    recurrence: Optional[Recurrence] = None,
    end_date: Optional[date] = None,
    is_active: Optional[bool] = None,
) -> Task:
    if name is not None:
        task.name = name
    if description is not None:
        task.description = description
    if start_date is not None:
        task.start_date = start_date
    task.end_date = end_date if end_date is not None else task.end_date
    if recurrence is not None:
        task.recurrence = recurrence
    if is_active is not None:
        task.is_active = is_active
    task.save(update_fields=['name', 'description', 'start_date', 'end_date', 'recurrence', 'is_active', 'updated_at'])
    return task


@transaction.atomic
def task_delete(*, task: Task) -> None:
    task.delete()
