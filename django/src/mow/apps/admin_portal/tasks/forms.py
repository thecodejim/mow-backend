from __future__ import annotations

from django import forms
from recurrence.forms import RecurrenceField as RecurrenceFormField

from mow.apps.admin_portal.models import Task


class TaskForm(forms.ModelForm):
    # Use the django-recurrence widget (powerful but straightforward)
    recurrence = RecurrenceFormField(required=False)

    class Meta:
        model = Task
        fields = ["name", "description", "start_date", "end_date", "recurrence", "is_active"]
        widgets = {
            "name": forms.TextInput(attrs={"placeholder": "e.g., Send weekly newsletter"}),
            "description": forms.Textarea(attrs={"rows": 3}),
            "start_date": forms.DateInput(attrs={"type": "date"}),
            "end_date": forms.DateInput(attrs={"type": "date"}),
        }
