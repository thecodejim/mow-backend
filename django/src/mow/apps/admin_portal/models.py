from __future__ import annotations

from django.db import models
from django.contrib.auth import get_user_model

from datetime import datetime, timedelta
from typing import Iterable, Optional

from django.utils import timezone
from recurrence.fields import RecurrenceField

User = get_user_model()


class Route(models.Model):
    name = models.CharField(max_length=255, blank=True)
    created_by = models.ForeignKey(User, on_delete=models.CASCADE, related_name='routes')
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    # Calculated fields
    total_distance = models.FloatField(default=0.0, help_text='Total distance in miles')
    total_duration = models.IntegerField(default=0, help_text='Total duration in minutes')

    class Meta:
        ordering = ['-created_at']

    def __str__(self):
        return self.name or f'Route #{self.id}'

    @property
    def stop_count(self):
        return self.stops.count()


class Stop(models.Model):
    route = models.ForeignKey(Route, on_delete=models.CASCADE, related_name='stops')
    name = models.CharField(max_length=255)
    address = models.CharField(max_length=500)

    # Google Maps data
    latitude = models.FloatField(null=True, blank=True)
    longitude = models.FloatField(null=True, blank=True)
    place_id = models.CharField(max_length=255, blank=True)

    # Ordering
    order = models.PositiveIntegerField(default=0)

    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ['route', 'order']
        unique_together = ['route', 'order']

    def __str__(self):
        return f'{self.name} - {self.address}'

class Task(models.Model):
    """
    A simple recurring task using django-recurrence.
    Note: templates live in admin_portal/templates per your convention.
    """
    name = models.CharField(max_length=200)
    description = models.TextField(blank=True)
    # When does the first instance start? (date only keeps UI simple)
    start_date = models.DateField()
    # Optional hard stop for the schedule (not required)
    end_date = models.DateField(null=True, blank=True)
    # Recurrence rules; uses django-recurrence editor in the form
    recurrence = RecurrenceField(null=True, blank=True)
    is_active = models.BooleanField(default=True)

    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["name"]

    def __str__(self) -> str:
        return self.name

    # ---- Convenience helpers (thin but useful) ----
    def _occurrence_window(
        self,
        *,
        from_dt: Optional[datetime] = None,
        to_dt: Optional[datetime] = None,
        days_ahead: int = 365
    ) -> tuple[datetime, datetime]:
        """
        Compute a reasonable window for querying occurrences.
        """
        # Use midnight in current timezone for start
        tz = timezone.get_current_timezone()
        if from_dt is None:
            # Use today's midnight or task start, whichever is later
            today = timezone.localdate()
            anchor = max(today, self.start_date)
            from_dt = timezone.make_aware(datetime.combine(anchor, datetime.min.time()), tz)

        if to_dt is None:
            # default: a year ahead for safety
            to_dt = from_dt + timedelta(days=days_ahead)

        # If the task has an end_date, don't query beyond it
        if self.end_date:
            hard_stop = timezone.make_aware(datetime.combine(self.end_date, datetime.max.time()), tz)
            to_dt = min(to_dt, hard_stop)

        return from_dt, to_dt

    def upcoming_occurrences(
        self,
        *,
        limit: int = 10,
        from_dt: Optional[datetime] = None,
        to_dt: Optional[datetime] = None
    ) -> list[datetime]:
        """
        Return the next N occurrence datetimes (local tz) >= from_dt
        """
        if not self.is_active or not self.recurrence:
            return []

        from_dt, to_dt = self._occurrence_window(from_dt=from_dt, to_dt=to_dt)

        # recurrence.occurrences() yields datetimes
        occs: Iterable[datetime] = self.recurrence.occurrences(dtstart=from_dt, dtend=to_dt)
        out: list[datetime] = []
        for dt in occs:
            if dt >= from_dt:
                out.append(dt)
            if len(out) >= limit:
                break
        return out
