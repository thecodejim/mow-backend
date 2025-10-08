from typing import Optional, Dict, Any

from django.db.models import QuerySet

from mow.apps.accounts.models import User
from mow.apps.accounts.selectors import user_list as accounts_user_list


def user_report_list(
        *,
        filters: Optional[Dict[str, Any]] = None,
        role: Optional[str] = None
) -> QuerySet[User]:
    """
    Selector for retrieving users for reporting purposes.

    Args:
        filters: Standard filter dict passed to accounts.user_list
        role: Quick filter for a specific role
    """
    filters = filters or {}

    # Apply role filter if provided
    if role:
        filters['role'] = role

    # Default ordering for reports
    if 'ordering' not in filters:
        filters['ordering'] = 'username'

    return accounts_user_list(filters=filters)
