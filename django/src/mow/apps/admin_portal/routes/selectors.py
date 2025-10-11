from typing import Optional

from django.db.models import QuerySet, Count, Prefetch
from django.contrib.auth import get_user_model

from mow.apps.admin_portal.models import Route, Stop

User = get_user_model()


def route_list(*, user: User) -> QuerySet[Route]:
    """
    Get all routes for a user with stop counts.
    """
    return Route.objects.filter(created_by=user).annotate(stops_count=Count('stops')).select_related('created_by')


def route_list_with_stop_counts() -> QuerySet[Route]:
    """Get all routes with annotated stop counts to avoid N+1 queries."""
    return Route.objects.annotate(
        stops_count=Count('stops')
    ).order_by('-created_at')


def route_get(*, route_id: int, user: User) -> Optional[Route]:
    """
    Get a single route with all stops prefetched.
    """
    try:
        return (
            Route.objects.select_related('created_by')
            .prefetch_related(Prefetch('stops', queryset=Stop.objects.order_by('order')))
            .get(id=route_id, created_by=user)
        )
    except Route.DoesNotExist:
        return None


def stop_get(*, stop_id: int, user: User) -> Optional[Stop]:
    """
    Get a single stop, ensuring user owns the route.
    """
    try:
        return Stop.objects.select_related('route').get(id=stop_id, route__created_by=user)
    except Stop.DoesNotExist:
        return None


def stop_list_for_route(*, route: Route) -> QuerySet[Stop]:
    """
    Get all stops for a route, ordered.
    """
    return route.stops.all().order_by('order')
