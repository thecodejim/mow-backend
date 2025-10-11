from django.contrib import admin
from django.db.models import Count
from .models import Route, Stop, Order


@admin.register(Route)
class RouteAdmin(admin.ModelAdmin):
    list_display = ['name', 'created_by', 'stop_count', 'total_distance', 'total_duration', 'created_at']
    list_filter = ['created_at', 'created_by']
    search_fields = ['name', 'created_by__username']
    readonly_fields = ['created_at', 'updated_at']

    def get_queryset(self, request):
        # Override the default queryset to use an annotated one.
        queryset = super().get_queryset(request)
        queryset = queryset.annotate(
            _stop_count=Count('stops')  # Annotate the count of stops
        )
        return queryset

    def stop_count(self, obj):
        # Now, this method reads the pre-calculated value instead of
        # hitting the database again. It's very fast.
        return obj._stop_count

    # Set the column header in the admin list view.
    stop_count.short_description = 'Stops'
    # Allow sorting by this column.
    stop_count.admin_order_field = '_stop_count'


@admin.register(Stop)
class StopAdmin(admin.ModelAdmin):
    list_display = ['name', 'route', 'address', 'order', 'created_at']
    list_filter = ['route', 'created_at']
    search_fields = ['name', 'address']
    readonly_fields = ['created_at', 'updated_at']
    ordering = ['route', 'order']


@admin.register(Order)
class OrderAdmin(admin.ModelAdmin):
    list_display = ('name', 'start_date', 'end_date', 'is_active')
    search_fields = ('name', 'description')
    list_filter = ('is_active',)
