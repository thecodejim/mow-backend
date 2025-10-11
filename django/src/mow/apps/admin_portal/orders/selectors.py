from __future__ import annotations
from datetime import date, datetime, time, timedelta
import calendar
from typing import Optional, Iterable, Dict, Any

from django.utils import timezone

from django.db.models import QuerySet

from mow.apps.admin_portal.models import Order


def order_list(*, filters: Optional[Dict[str, Any]] = None) -> QuerySet[Order]:
    """
    Return orders filtered/ordered per filters (thin, predictable).
    Supported filters: is_active, search, ordering
    """
    filters = filters or {}
    qs = Order.objects.all()

    is_active = filters.get('is_active')
    if is_active is not None:
        qs = qs.filter(is_active=bool(is_active))

    search = filters.get('search')
    if search:
        qs = qs.filter(name__icontains=search)

    ordering = filters.get('ordering', 'name')
    return qs.order_by(ordering)


def order_get(*, order_id: int) -> Order:
    return Order.objects.get(pk=order_id)


def order_upcoming_occurrences(
    *,
    order: Order,
    limit: int = 10,
    from_dt: Optional[datetime] = None,
    to_dt: Optional[datetime] = None,
    drop_initial_if_offrule: bool = True,
) -> list[datetime]:
    """
    Return the next N occurrences >= from_dt (local tz), robust to date-only EXDATEs.
    Also (optionally) drops a bare start_date that doesn't match any rule weekday.
    """
    if not order.is_active or not order.recurrence:
        return []

    tz = timezone.get_current_timezone()

    # Build window and a stable base_start at local midnight of the order start
    from_dt, to_dt = order._occurrence_window(from_dt=from_dt, to_dt=to_dt)
    base_start = timezone.make_aware(datetime.combine(order.start_date, time.min), tz)

    # 1) Expand main occurrences in the target window.
    occ_iter: Iterable[datetime] = order.recurrence.occurrences(dtstart=base_start, dtend=to_dt)

    # 2) Build an exclusion set of *dates* from EXDATEs only (EXRULEs are applied by occurrences()).
    ex_dates = set()
    for ex in getattr(order.recurrence, "exdates", []) or []:
        if isinstance(ex, datetime):
            ex_local = timezone.localtime(ex)
            ex_dates.add(ex_local.date())
        else:
            ex_dates.add(ex)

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
        if first.date() == order.start_date and getattr(order.recurrence, 'rrules', []):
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
            for r in order.recurrence.rrules:
                allowed_weekdays |= extract_weekdays(r)

            # If rules impose weekdays and today's weekday isn't allowed, consider dropping,
            # but keep it if explicitly included via an RDATE for that day.
            rdate_dates = {
                d if not isinstance(d, datetime) else timezone.localtime(d).date()
                for d in (getattr(order.recurrence, 'rdates', []) or [])
            }

            todays_wk = first.weekday()  # 0=Mon .. 6=Sun
            if allowed_weekdays and todays_wk not in allowed_weekdays and order.start_date not in rdate_dates:
                out = out[1:]

    return out


def order_month_calendar(
    *,
    order: Order,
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
    base_start = timezone.make_aware(datetime.combine(order.start_date, time.min), tz)
    window_start = timezone.make_aware(datetime.combine(first_day, time.min), tz)
    window_end = timezone.make_aware(datetime.combine(last_day + timedelta(days=1), time.min), tz)

    # Exclusion dates (local date set) – EXRULES are already applied by occurrences()
    ex_dates = set()
    for ex in (getattr(order.recurrence, "exdates", []) or []):
        if isinstance(ex, datetime):
            ex_dates.add(timezone.localtime(ex).date())
        else:
            ex_dates.add(ex)

    # Occurrences in window (before filtering)
    occ_dates = set()
    if order.is_active and order.recurrence:
        for dt in order.recurrence.occurrences(dtstart=base_start, dtend=window_end):
            if dt >= window_start and dt < window_end:
                occ_dates.add(timezone.localtime(dt).date())

    # Explicit includes (RDATE) should always count as occurrences
    for rd in getattr(order.recurrence, 'rdates', []) or []:
        rd_date = timezone.localtime(rd).date() if isinstance(rd, datetime) else rd
        if first_day <= rd_date <= last_day:
            occ_dates.add(rd_date)

    # Apply exclusions at the DATE level
    final_occ_dates = {d for d in occ_dates if d not in ex_dates}

    # Apply exclusions at the DATE level
    final_occ_dates = {d for d in occ_dates if d not in ex_dates}

    # remove start_date if it doesn't match any rule weekday, unless it's explicitly included via RDATE
    if order.is_active and order.recurrence and first_day <= order.start_date <= last_day:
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
        for r in getattr(order.recurrence, 'rrules', []) or []:
            allowed_weekdays |= extract_weekdays(r)

        rdate_dates = {
            (timezone.localtime(rd).date() if isinstance(rd, datetime) else rd)
            for rd in (getattr(order.recurrence, 'rdates', []) or [])
        }

        if order.start_date in final_occ_dates:
            wk = order.start_date.weekday()  # 0=Mon..6=Sun
            if allowed_weekdays and wk not in allowed_weekdays and order.start_date not in rdate_dates:
                final_occ_dates.discard(order.start_date)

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
