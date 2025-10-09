from typing import List, Dict, Any, Optional, Tuple
import googlemaps
from django.db import transaction
from django.core.exceptions import ValidationError
from django.contrib.auth import get_user_model

from mow.env import GOOGLE_MAPS_API_KEY
from mow.apps.admin_portal.models import Route, Stop

User = get_user_model()


def _get_gmaps_client():
    """Get Google Maps client instance."""
    if not GOOGLE_MAPS_API_KEY:
        raise ValidationError("Google Maps API key not configured")
    return googlemaps.Client(key=GOOGLE_MAPS_API_KEY)


@transaction.atomic
def route_create(*, user: User, name: str = "") -> Route:
    """
    Create a new empty route.
    """
    route = Route(
        created_by=user,
        name=name or f"Route #{Route.objects.filter(created_by=user).count() + 1}"
    )
    route.full_clean()
    route.save()

    return route


@transaction.atomic
def route_update(
        *,
        route: Route,
        name: Optional[str] = None,
        total_distance: Optional[float] = None,
        total_duration: Optional[int] = None
) -> Route:
    """
    Update route fields.
    """
    if name is not None:
        route.name = name
    if total_distance is not None:
        route.total_distance = total_distance
    if total_duration is not None:
        route.total_duration = total_duration

    route.full_clean()
    route.save()

    return route


@transaction.atomic
def route_delete(*, route: Route) -> None:
    """
    Delete a route and all its stops.
    """
    route.delete()


@transaction.atomic
def stop_create(
        *,
        route: Route,
        name: str,
        address: str,
        latitude: Optional[float] = None,
        longitude: Optional[float] = None,
        place_id: Optional[str] = None
) -> Stop:
    """
    Create a new stop for a route.
    Places it at the end of the route by default.
    """
    # Get the next order number
    from django.db.models import Max

    max_order = route.stops.aggregate(Max('order'))['order__max']
    next_order = 0 if max_order is None else max_order + 1

    stop = Stop(
        route=route,
        name=name,
        address=address,
        latitude=latitude,
        longitude=longitude,
        place_id=place_id,
        order=next_order
    )
    stop.full_clean()
    stop.save()

    return stop


@transaction.atomic
def stop_update(
        *,
        stop: Stop,
        name: Optional[str] = None,
        address: Optional[str] = None,
        latitude: Optional[float] = None,
        longitude: Optional[float] = None,
        place_id: Optional[str] = None
) -> Stop:
    """
    Update stop fields.
    """
    if name is not None:
        stop.name = name
    if address is not None:
        stop.address = address
    if latitude is not None:
        stop.latitude = latitude
    if longitude is not None:
        stop.longitude = longitude
    if place_id is not None:
        stop.place_id = place_id

    stop.full_clean()
    stop.save()

    return stop


@transaction.atomic
def stop_delete(*, stop: Stop) -> None:
    """
    Delete a stop and reorder remaining stops.
    """
    route = stop.route
    order = stop.order

    stop.delete()

    # Reorder remaining stops
    stops_to_reorder = route.stops.filter(order__gt=order).order_by('order')
    for s in stops_to_reorder:
        s.order -= 1
        s.save(update_fields=['order'])


@transaction.atomic
def stops_reorder(*, route: Route, stop_ids: List[int]) -> None:
    """
    Reorder stops based on provided list of stop IDs.
    """
    stops = {stop.id: stop for stop in route.stops.all()}

    if set(stop_ids) != set(stops.keys()):
        raise ValidationError("Stop IDs don't match route stops")

    for order, stop_id in enumerate(stop_ids):
        stop = stops[stop_id]
        stop.order = order
        stop.save(update_fields=['order'])


def geocode_address(*, address: str) -> Optional[Dict[str, Any]]:
    """
    Geocode an address using Google Maps API.
    Returns dict with lat, lng, formatted_address, place_id or None if not found.
    """
    try:
        gmaps = _get_gmaps_client()
        results = gmaps.geocode(address)

        if not results:
            return None

        result = results[0]
        location = result['geometry']['location']

        return {
            'latitude': location['lat'],
            'longitude': location['lng'],
            'formatted_address': result['formatted_address'],
            'place_id': result.get('place_id', '')
        }
    except Exception:
        return None


def optimize_route(*, stops: List[Stop]) -> Tuple[List[int], float, int]:
    """
    Optimize route using Google Maps Directions API.
    Returns (optimized_stop_ids, total_distance_miles, total_duration_minutes)
    """
    if len(stops) < 2:
        return [s.id for s in stops], 0.0, 0

    try:
        gmaps = _get_gmaps_client()

        # Build waypoints
        origin = f"{stops[0].latitude},{stops[0].longitude}"
        destination = f"{stops[-1].latitude},{stops[-1].longitude}"
        waypoints = [
            f"{s.latitude},{s.longitude}"
            for s in stops[1:-1]
        ] if len(stops) > 2 else []

        # Get optimized route
        result = gmaps.directions(
            origin=origin,
            destination=destination,
            waypoints=waypoints,
            optimize_waypoints=True if waypoints else False,
            mode="driving"
        )

        if not result:
            return [s.id for s in stops], 0.0, 0

        route_data = result[0]
        legs = route_data['legs']

        # Calculate totals
        total_distance_meters = sum(leg['distance']['value'] for leg in legs)
        total_duration_seconds = sum(leg['duration']['value'] for leg in legs)

        total_distance_miles = total_distance_meters / 1609.34
        total_duration_minutes = total_duration_seconds // 60

        # Get optimized order
        waypoint_order = route_data.get('waypoint_order', [])
        optimized_ids = [stops[0].id]

        if waypoints:
            middle_stops = stops[1:-1]
            optimized_ids.extend([middle_stops[i].id for i in waypoint_order])

        optimized_ids.append(stops[-1].id)

        return optimized_ids, total_distance_miles, total_duration_minutes

    except Exception:
        return [s.id for s in stops], 0.0, 0
