from __future__ import annotations
from datetime import datetime, timedelta, time
from typing import Iterable, Optional

from django.db import models
from django.utils import timezone
from recurrence.fields import RecurrenceField

from django.contrib.auth import get_user_model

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
    name = models.CharField(max_length=200)
    description = models.TextField(blank=True)
    start_date = models.DateField()
    end_date = models.DateField(null=True, blank=True)
    recurrence = RecurrenceField(null=True, blank=True)
    is_active = models.BooleanField(default=True)

    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ['name']

    def __str__(self) -> str:
        return self.name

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

    def upcoming_occurrences(
        self,
        *,
        limit: int = 10,
        from_dt: Optional[datetime] = None,
        to_dt: Optional[datetime] = None,
        drop_initial_if_offrule: bool = True,  # optional: see note below
    ) -> list[datetime]:
        """
        Return the next N occurrences >= from_dt (local tz), robust to date-only EXDATEs.
        Also (optionally) drops a bare start_date that doesn't match any rule weekday.
        """
        if not self.is_active or not self.recurrence:
            return []

        tz = timezone.get_current_timezone()

        # Build window and a stable base_start at local midnight of the task start
        from_dt, to_dt = self._occurrence_window(from_dt=from_dt, to_dt=to_dt)
        base_start = timezone.make_aware(datetime.combine(self.start_date, time.min), tz)

        # 1) Expand main occurrences in the target window.
        occ_iter: Iterable[datetime] = self.recurrence.occurrences(dtstart=base_start, dtend=to_dt)

        # 2) Build an exclusion set of *dates* from exdates + exrules expanded in-window.
        ex_dates = set()
        # explicit exdates (may be date-only or datetime)
        for ex in getattr(self.recurrence, 'exdates', []) or []:
            if isinstance(ex, datetime):
                ex_local = timezone.localtime(ex)
                ex_dates.add(ex_local.date())
            else:
                # date-only
                ex_dates.add(ex)

        # exrules (recurring exclusions) – expand them in the same window
        for exr in getattr(self.recurrence, 'exrules', []) or []:
            for exdt in exr.between(base_start, to_dt, inc=True):
                ex_dates.add(timezone.localtime(exdt).date())

        # 3) Collect, filtering out anything whose *local date* matches an ex-date.
        out: list[datetime] = []
        for dt in occ_iter:
            if dt < from_dt:
                continue
            if timezone.localtime(dt).date() in ex_dates:
                continue
            out.append(dt)
            if len(out) >= limit:
                break

        # 4) Optionally drop a lone start_date that doesn't match any rule weekday.
        if drop_initial_if_offrule and out:
            first = out[0]
            if first.date() == self.start_date and getattr(self.recurrence, 'rrules', []):
                # Build allowed weekdays from rules, supporting both byweekday and byday.
                def extract_weekdays(rule) -> set[int]:
                    vals = set()

                    # dateutil / recurrence may expose either attr name
                    bw = getattr(rule, 'byweekday', None)
                    if bw is None:
                        bw = getattr(rule, 'byday', None)

                    if bw is None:
                        # no restriction => all weekdays allowed
                        return set(range(7))

                    # Normalize to iterable
                    if isinstance(bw, (int, str)) or getattr(bw, 'weekday', None) is not None:
                        bw = [bw]

                    for v in bw:
                        if isinstance(v, int):
                            vals.add(v % 7)
                        elif isinstance(v, str):
                            # Map strings like 'MO','TU','WE','TH','FR','SA','SU'
                            mapping = {'MO': 0, 'TU': 1, 'WE': 2, 'TH': 3, 'FR': 4, 'SA': 5, 'SU': 6}
                            vals.add(mapping.get(v.upper(), -1))
                        else:
                            # dateutil.rrule weekday object
                            wd = getattr(v, 'weekday', None)
                            if wd is not None:
                                vals.add(int(wd) % 7)
                    # Filter any unknowns
                    return {w for w in vals if 0 <= w <= 6}

                allowed_weekdays: set[int] = set()
                for r in self.recurrence.rrules:
                    allowed_weekdays |= extract_weekdays(r)

                # If rules impose weekdays and today's weekday isn't allowed, consider dropping,
                # but keep it if explicitly included via an RDATE for that day.
                rdate_dates = {
                    d if not isinstance(d, datetime) else timezone.localtime(d).date()
                    for d in (getattr(self.recurrence, 'rdates', []) or [])
                }

                todays_wk = first.weekday()  # 0=Mon .. 6=Sun
                if allowed_weekdays and todays_wk not in allowed_weekdays and self.start_date not in rdate_dates:
                    out = out[1:]

        return out
