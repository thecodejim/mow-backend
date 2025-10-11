from __future__ import annotations

from django import forms
from recurrence.forms import RecurrenceField as RecurrenceFormField

from mow.apps.admin_portal.models import Order


class OrderForm(forms.ModelForm):
    recurrence = RecurrenceFormField(required=False)

    class Meta:
        model = Order
        fields = ['name', 'description', 'start_date', 'end_date', 'recurrence', 'is_active']
        widgets = {
            'name': forms.TextInput(attrs={'placeholder': 'e.g., Low sodium MWF'}),
            'description': forms.Textarea(attrs={'rows': 3}),
            'start_date': forms.DateInput(attrs={'type': 'date'}),
            'end_date': forms.DateInput(attrs={'type': 'date'}),
        }
