from __future__ import annotations
from datetime import date, datetime, time, timedelta
import calendar
from typing import Optional, Dict, Any

from django.utils import timezone

from django.db.models import QuerySet

from mow.apps.admin_portal.models import Task


def task_list(*, filters: Optional[Dict[str, Any]] = None) -> QuerySet[Task]:
    """
    Return tasks filtered/ordered per filters (thin, predictable).
    Supported filters: is_active, search, ordering
    """
    filters = filters or {}
    qs = Task.objects.all()

    is_active = filters.get('is_active')
    if is_active is not None:
        qs = qs.filter(is_active=bool(is_active))

    search = filters.get('search')
    if search:
        qs = qs.filter(name__icontains=search)

    ordering = filters.get('ordering', 'name')
    return qs.order_by(ordering)


def task_get(*, task_id: int) -> Task:
    return Task.objects.get(pk=task_id)


def task_upcoming_occurrences(*, task: Task, limit: int = 10, from_dt: datetime | None = None) -> list[datetime]:
    """
    Let the model figure out a sensible from_dt (midnight) when None.
    """
    return task.upcoming_occurrences(limit=limit, from_dt=from_dt)


def task_month_calendar(
    *,
    task: Task,
    year: int,
    month: int,
) -> dict:
    """
    Build a month calendar matrix for (year, month) with flags:
      - is_current_month
      - is_occurrence (after exclusions)
      - is_excluded (EXDATE/EXRULE hit)
      - is_today
    Returns:
      {
        "weeks": [[{ "date": date, "is_current_month": bool, "is_today": bool,
                     "is_occurrence": bool, "is_excluded": bool }]],
        "first_day": date, "last_day": date,
        "prev_year": int, "prev_month": int, "next_year": int, "next_month": int,
        "month_name": str, "year": int
      }
    """
    tz = timezone.get_current_timezone()
    cal = calendar.Calendar(firstweekday=0)  # Monday=0 per Python; change if you prefer Sun start

    first_day = date(year, month, 1)
    _, last_day_num = calendar.monthrange(year, month)
    last_day = date(year, month, last_day_num)

    # Navigation helpers
    if month == 1:
        prev_month, prev_year = 12, year - 1
    else:
        prev_month, prev_year = month - 1, year

    if month == 12:
        next_month, next_year = 1, year + 1
    else:
        next_month, next_year = month + 1, year

    # Build window and sets we need (reuse model’s semantics)
    base_start = timezone.make_aware(datetime.combine(task.start_date, time.min), tz)
    window_start = timezone.make_aware(datetime.combine(first_day, time.min), tz)
    window_end = timezone.make_aware(datetime.combine(last_day + timedelta(days=1), time.min), tz)

    # Exclusion dates (local date set) – EXRULES are already applied by occurrences()
    ex_dates = set()
    for ex in (getattr(task.recurrence, "exdates", []) or []):
        if isinstance(ex, datetime):
            ex_dates.add(timezone.localtime(ex).date())
        else:
            ex_dates.add(ex)

    # for exr in getattr(task.recurrence, 'exrules', []) or []:
    #     for exdt in exr.between(base_start, window_end, inc=True):
    #         ex_dates.add(timezone.localtime(exdt).date())

    # Occurrences in window (before filtering)
    occ_dates = set()
    if task.is_active and task.recurrence:
        for dt in task.recurrence.occurrences(dtstart=base_start, dtend=window_end):
            if dt >= window_start and dt < window_end:
                occ_dates.add(timezone.localtime(dt).date())

    # Explicit includes (RDATE) should always count as occurrences
    for rd in getattr(task.recurrence, 'rdates', []) or []:
        rd_date = timezone.localtime(rd).date() if isinstance(rd, datetime) else rd
        if first_day <= rd_date <= last_day:
            occ_dates.add(rd_date)

    # Apply exclusions at the DATE level
    final_occ_dates = {d for d in occ_dates if d not in ex_dates}

    # Apply exclusions at the DATE level
    final_occ_dates = {d for d in occ_dates if d not in ex_dates}

    # remove start_date if it doesn't match any rule weekday, unless it's explicitly included via RDATE
    if task.is_active and task.recurrence and first_day <= task.start_date <= last_day:
        # Gather allowed weekdays from rrules (supports byweekday/byday/int/weekday objects)
        def extract_weekdays(rule) -> set[int]:
            vals = set()
            bw = getattr(rule, 'byweekday', None)
            if bw is None:
                bw = getattr(rule, 'byday', None)
            if bw is None:
                # No weekday restriction => all weekdays allowed
                return set(range(7))
            if isinstance(bw, (int, str)) or getattr(bw, 'weekday', None) is not None:
                bw = [bw]
            for v in bw:
                if isinstance(v, int):
                    vals.add(v % 7)
                elif isinstance(v, str):
                    mapping = {'MO': 0, 'TU': 1, 'WE': 2, 'TH': 3, 'FR': 4, 'SA': 5, 'SU': 6}
                    if v.upper() in mapping:
                        vals.add(mapping[v.upper()])
                else:
                    wd = getattr(v, 'weekday', None)
                    if wd is not None:
                        vals.add(int(wd) % 7)
            return {w for w in vals if 0 <= w <= 6}

        allowed_weekdays: set[int] = set()
        for r in getattr(task.recurrence, 'rrules', []) or []:
            allowed_weekdays |= extract_weekdays(r)

        rdate_dates = {
            (timezone.localtime(rd).date() if isinstance(rd, datetime) else rd)
            for rd in (getattr(task.recurrence, 'rdates', []) or [])
        }

        if task.start_date in final_occ_dates:
            wk = task.start_date.weekday()  # 0=Mon..6=Sun
            if allowed_weekdays and wk not in allowed_weekdays and task.start_date not in rdate_dates:
                final_occ_dates.discard(task.start_date)

    today = timezone.localdate()

    # Build calendar matrix (weeks)
    weeks = []
    for week in cal.monthdatescalendar(year, month):
        week_cells = []
        for d in week:
            is_current = d.month == month
            is_occ = d in final_occ_dates if is_current else False
            is_excluded = (d in ex_dates) if is_current else False
            week_cells.append(
                {
                    'date': d,
                    'is_current_month': is_current,
                    'is_today': (d == today),
                    'is_occurrence': is_occ,
                    'is_excluded': is_excluded,
                }
            )
        weeks.append(week_cells)

    month_name = calendar.month_name[month]

    return {
        'weeks': weeks,
        'first_day': first_day,
        'last_day': last_day,
        'prev_year': prev_year,
        'prev_month': prev_month,
        'next_year': next_year,
        'next_month': next_month,
        'month_name': month_name,
        'year': year,
    }
