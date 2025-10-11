from __future__ import annotations
from typing import Optional
from datetime import date

from django.db import transaction
from recurrence import Recurrence

from mow.apps.admin_portal.models import Order


@transaction.atomic
def order_create(
    *,
    name: str,
    start_date: date,
    description: str = '',
    recurrence: Optional[Recurrence] = None,
    end_date: Optional[date] = None,
    is_active: bool = True,
) -> Order:
    return Order.objects.create(
        name=name,
        description=description,
        start_date=start_date,
        end_date=end_date,
        recurrence=recurrence,
        is_active=is_active,
    )


@transaction.atomic
def order_update(
    *,
    order: Order,
    name: Optional[str] = None,
    start_date: Optional[date] = None,
    description: Optional[str] = None,
    recurrence: Optional[Recurrence] = None,
    end_date: Optional[date] = None,
    is_active: Optional[bool] = None,
) -> Order:
    if name is not None:
        order.name = name
    if description is not None:
        order.description = description
    if start_date is not None:
        order.start_date = start_date
    order.end_date = end_date if end_date is not None else order.end_date
    if recurrence is not None:
        order.recurrence = recurrence
    if is_active is not None:
        order.is_active = is_active
    order.save(update_fields=['name', 'description', 'start_date', 'end_date', 'recurrence', 'is_active', 'updated_at'])
    return order


@transaction.atomic
def order_delete(*, order: Order) -> None:
    order.delete()
