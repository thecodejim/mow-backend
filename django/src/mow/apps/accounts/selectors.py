from typing import Optional, Dict, Any

import django_filters
from django.contrib.auth import get_user_model
from django.db.models import QuerySet, Q

User = get_user_model()


class UserFilter(django_filters.FilterSet):
    """
    Central place for all filtering and ordering logic for Users.
    This keeps the API layer thin.
    """

    # Concrete field filters
    id = django_filters.NumberFilter(field_name="id", lookup_expr="exact")
    username = django_filters.CharFilter(field_name="username", lookup_expr="iexact")
    email = django_filters.CharFilter(field_name="email", lookup_expr="iexact")
    role = django_filters.CharFilter(field_name="role", lookup_expr="iexact")

    # Global search across a few text fields
    search = django_filters.CharFilter(method="filter_search")

    # Ordering via ?ordering=
    # e.g. ?ordering=username or ?ordering=-email
    ordering = django_filters.OrderingFilter(
        fields=(
            ("username", "username"),
            ("email", "email"),
            ("id", "id"),
        ),
        field_labels={
            "username": "Username",
            "email": "Email",
            "id": "ID",
        },
    )

    class Meta:
        model = User
        # These names must match the defined filters above (not required, but explicit)
        fields = ("id", "username", "email", "role", "search", "ordering")

    def filter_search(self, queryset: QuerySet, name: str, value: str) -> QuerySet:
        if not value:
            return queryset
        expr = (
            Q(username__icontains=value) |
            Q(email__icontains=value)
        )
        return queryset.filter(expr)


def user_list(*, filters: Optional[Dict[str, Any]] = None) -> QuerySet[User]:
    """
    Selector to retrieve a list of users with all filtering + ordering applied.
    The API should pass validated query params here.
    """
    filters = filters or {}
    qs = User.objects.all()
    # UserFilter handles search + ordering + exact field filters
    return UserFilter(filters, qs).qs
