from django.contrib import admin
from .models import Route, Stop, Task


@admin.register(Route)
class RouteAdmin(admin.ModelAdmin):
    list_display = ['name', 'created_by', 'stop_count', 'total_distance', 'total_duration', 'created_at']
    list_filter = ['created_at', 'created_by']
    search_fields = ['name', 'created_by__username']
    readonly_fields = ['created_at', 'updated_at']

    def stop_count(self, obj):
        return obj.stops.count()

    stop_count.short_description = 'Stops'


@admin.register(Stop)
class StopAdmin(admin.ModelAdmin):
    list_display = ['name', 'route', 'address', 'order', 'created_at']
    list_filter = ['route', 'created_at']
    search_fields = ['name', 'address']
    readonly_fields = ['created_at', 'updated_at']
    ordering = ['route', 'order']


@admin.register(Task)
class TaskAdmin(admin.ModelAdmin):
    list_display = ('name', 'start_date', 'end_date', 'is_active')
    search_fields = ('name', 'description')
    list_filter = ('is_active',)
