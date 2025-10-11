from __future__ import annotations
from datetime import datetime, timedelta, time
from typing import Optional

from django.db import models
from django.db.models import Q, F
from django.utils import timezone
from recurrence.fields import RecurrenceField

from mow.apps.common.models import BaseModel

from django.contrib.auth import get_user_model

User = get_user_model()


class Route(BaseModel):
    name = models.CharField(max_length=255, blank=True)
    created_by = models.ForeignKey(User, on_delete=models.CASCADE, related_name='routes')

    # Calculated fields
    total_distance = models.FloatField(default=0.0, editable=False, help_text='Total distance in miles')
    total_duration = models.IntegerField(default=0, editable=False, help_text='Total duration in minutes')

    class Meta:
        ordering = ['-created_at']

    def __str__(self):
        return self.name or f'Route #{self.id}'


class Stop(BaseModel):
    name = models.CharField(max_length=255)
    route = models.ForeignKey(Route, on_delete=models.CASCADE, related_name='stops')
    address = models.CharField(max_length=500)

    # Google Maps data
    latitude = models.FloatField(null=True, blank=True)
    longitude = models.FloatField(null=True, blank=True)
    place_id = models.CharField(max_length=255, blank=True)

    # Ordering
    order = models.PositiveIntegerField(default=0)

    class Meta:
        ordering = ['route', 'order']
        unique_together = ['route', 'order']
        constraints = [
            models.UniqueConstraint(
                fields=['route', 'order'], name='uniq_stop_route_order'
            ),
            models.CheckConstraint(
                name='lat_range_valid',
                check=Q(latitude__isnull=True) | Q(latitude__gte=-90.0, latitude__lte=90.0),
            ),
            models.CheckConstraint(
                name='lng_range_valid',
                check=Q(longitude__isnull=True) | Q(longitude__gte=-180.0, longitude__lte=180.0),
            ),
        ]

    def __str__(self):
        return f'{self.name} - {self.address}'


class Order(BaseModel):
    name = models.CharField(max_length=200)
    description = models.TextField(blank=True)
    start_date = models.DateField()
    end_date = models.DateField(null=True, blank=True)
    recurrence = RecurrenceField(null=True, blank=True)
    is_active = models.BooleanField(default=True)

    class Meta:
        ordering = ['name']
        constraints = [
            models.CheckConstraint(
                name='end_on_or_after_start_or_null',
                check=Q(end_date__isnull=True) | Q(end_date__gte=F('start_date')),
            ),
        ]

    def __str__(self) -> str:
        return self.name

    def clean(self):
        if self.end_date and self.end_date < self.start_date:
            from django.core.exceptions import ValidationError
            raise ValidationError({'end_date': 'End date cannot be before start date.'})

    def _occurrence_window(
        self, *, from_dt: Optional[datetime] = None, to_dt: Optional[datetime] = None, days_ahead: int = 365
    ) -> tuple[datetime, datetime]:
        tz = timezone.get_current_timezone()

        if from_dt is None:
            today = timezone.localdate()
            anchor = max(today, self.start_date)
            from_dt = timezone.make_aware(datetime.combine(anchor, time.min), tz)

        if to_dt is None:
            to_dt = from_dt + timedelta(days=days_ahead)

        if self.end_date:
            hard_stop = timezone.make_aware(datetime.combine(self.end_date, time.max), tz)
            to_dt = min(to_dt, hard_stop)

        return from_dt, to_dt

    def upcoming_occurrences(self, **kwargs) -> list[datetime]:
        """Delegate to selector for complex occurrence logic."""
        from mow.apps.admin_portal.orders.selectors import order_upcoming_occurrences
        return order_upcoming_occurrences(order=self, **kwargs)
