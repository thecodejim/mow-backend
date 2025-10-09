from django.db import models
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
