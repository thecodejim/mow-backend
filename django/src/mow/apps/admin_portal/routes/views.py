from django.shortcuts import render, redirect
from django.views.decorators.http import require_http_methods
from django.views.decorators.cache import never_cache
from django.contrib import messages
from django.core.exceptions import ValidationError
from django.http import JsonResponse
import json

from mow.apps.accounts.models import User
from mow.apps.common.decorators import role_required
from mow.env import GOOGLE_MAPS_BROWSER_API_KEY

from .selectors import route_list, route_get, stop_get, stop_list_for_route
from .services import (
    route_create,
    route_update,
    route_delete,
    stop_create,
    stop_update,
    stop_delete,
    stops_reorder,
    geocode_address,
    optimize_route,
)


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET'])
def routes_list_view(request):
    """Display list of all routes."""
    routes = route_list(user=request.user)
    context = {'routes': routes}
    return render(request, 'admin_portal/routes/routes_list.html', context)


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET'])
def route_detail_view(request, route_id):
    """Display route details with stops and map."""
    route = route_get(route_id=route_id, user=request.user)

    if not route:
        messages.error(request, 'Route not found')
        return redirect('routes_list')

    stops = stop_list_for_route(route=route)

    context = {
        'route': route,
        'stops': stops,
        'google_maps_api_key': GOOGLE_MAPS_BROWSER_API_KEY,
    }
    return render(request, 'admin_portal/routes/route_detail.html', context)


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET', 'POST'])
def route_edit_view(request, route_id=None):
    """Edit or create a route."""
    route = None
    stops = []

    if route_id:
        route = route_get(route_id=route_id, user=request.user)
        if not route:
            messages.error(request, 'Route not found')
            return redirect('routes_list')
        stops = stop_list_for_route(route=route)

    if request.method == 'POST':
        action = request.POST.get('action')

        try:
            if action == 'save':
                name = request.POST.get('name', '').strip()

                if not route:
                    route = route_create(user=request.user, name=name)
                else:
                    route = route_update(route=route, name=name)

                messages.success(request, f"Route '{route.name}' saved successfully")
                return redirect('route_detail', route_id=route.id)

            elif action == 'delete':
                if route:
                    route_name = route.name
                    route_delete(route=route)
                    messages.success(request, f"Route '{route_name}' deleted")
                return redirect('routes_list')

        except ValidationError as e:
            messages.error(request, str(e))

    context = {
        'route': route,
        'stops': stops,
        'google_maps_api_key': GOOGLE_MAPS_BROWSER_API_KEY,
        'is_editing': True,
    }
    return render(request, 'admin_portal/routes/route_edit.html', context)


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET'])
def stop_detail_view(request, stop_id):
    """Display stop details."""
    stop = stop_get(stop_id=stop_id, user=request.user)

    if not stop:
        messages.error(request, 'Stop not found')
        return redirect('routes_list')

    context = {
        'stop': stop,
        'route': stop.route,
        'google_maps_api_key': GOOGLE_MAPS_BROWSER_API_KEY,
    }
    return render(request, 'admin_portal/routes/stop_detail.html', context)


@never_cache
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['GET', 'POST'])
def stop_edit_view(request, stop_id=None, route_id=None):
    """Edit or create a stop."""
    stop = None
    route = None

    if stop_id:
        stop = stop_get(stop_id=stop_id, user=request.user)
        if not stop:
            messages.error(request, 'Stop not found')
            return redirect('routes_list')
        route = stop.route
    elif route_id:
        route = route_get(route_id=route_id, user=request.user)
        if not route:
            messages.error(request, 'Route not found')
            return redirect('routes_list')

    if request.method == 'POST':
        action = request.POST.get('action')

        try:
            if action == 'save':
                name = request.POST.get('name', '').strip()
                address = request.POST.get('address', '').strip()

                if not name or not address:
                    raise ValidationError('Name and address are required')

                # Geocode the address
                geo_result = geocode_address(address=address)
                if not geo_result:
                    raise ValidationError('Could not geocode address. Please check the address and try again.')

                if stop:
                    stop = stop_update(
                        stop=stop,
                        name=name,
                        address=geo_result['formatted_address'],
                        latitude=geo_result['latitude'],
                        longitude=geo_result['longitude'],
                        place_id=geo_result['place_id'],
                    )
                else:
                    stop = stop_create(
                        route=route,
                        name=name,
                        address=geo_result['formatted_address'],
                        latitude=geo_result['latitude'],
                        longitude=geo_result['longitude'],
                        place_id=geo_result['place_id'],
                    )

                messages.success(request, f"Stop '{stop.name}' saved successfully")
                return redirect('route_edit', route_id=stop.route.id)

            elif action == 'delete':
                if stop:
                    route_id = stop.route.id
                    stop_name = stop.name
                    stop_delete(stop=stop)
                    messages.success(request, f"Stop '{stop_name}' deleted")
                    return redirect('route_edit', route_id=route_id)

        except ValidationError as e:
            messages.error(request, str(e))

    context = {
        'stop': stop,
        'route': route,
        'google_maps_api_key': GOOGLE_MAPS_BROWSER_API_KEY,
    }
    return render(request, 'admin_portal/routes/stop_edit.html', context)


# AJAX endpoints
@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['POST'])
def api_geocode(request):
    """AJAX endpoint for geocoding addresses."""
    try:
        data = json.loads(request.body)
        address = data.get('address', '').strip()

        if not address:
            return JsonResponse({'error': 'Address is required'}, status=400)

        result = geocode_address(address=address)
        if not result:
            return JsonResponse({'error': 'Address not found'}, status=404)

        return JsonResponse(result)

    except Exception as e:
        return JsonResponse({'error': str(e)}, status=500)


@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['POST'])
def api_optimize_route(request, route_id):
    """AJAX endpoint for optimizing route."""
    try:
        route = route_get(route_id=route_id, user=request.user)
        if not route:
            return JsonResponse({'error': 'Route not found'}, status=404)

        stops = list(stop_list_for_route(route=route))

        if len(stops) < 2:
            return JsonResponse({'error': 'Need at least 2 stops to optimize'}, status=400)

        optimized_ids, total_distance, total_duration = optimize_route(stops=stops)

        # Apply the optimization
        stops_reorder(route=route, stop_ids=optimized_ids)
        route_update(route=route, total_distance=total_distance, total_duration=total_duration)

        return JsonResponse(
            {
                'success': True,
                'optimized_order': optimized_ids,
                'total_distance': round(total_distance, 2),
                'total_duration': total_duration,
            }
        )

    except Exception as e:
        return JsonResponse({'error': str(e)}, status=500)


@role_required(User.Role.ADMIN, login_url='/login/')
@require_http_methods(['POST'])
def api_reorder_stops(request, route_id):
    """AJAX endpoint for manually reordering stops."""
    try:
        route = route_get(route_id=route_id, user=request.user)
        if not route:
            return JsonResponse({'error': 'Route not found'}, status=404)

        data = json.loads(request.body)
        stop_ids = data.get('stop_ids', [])

        stops_reorder(route=route, stop_ids=stop_ids)

        return JsonResponse({'success': True})

    except ValidationError as e:
        return JsonResponse({'error': str(e)}, status=400)
    except Exception as e:
        return JsonResponse({'error': str(e)}, status=500)
