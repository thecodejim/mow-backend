from __future__ import annotations
from typing import Any, Dict, Optional

from mow.apps.common.telemetry import (
    get_meter,
    span as _common_span,
    set_status_ok,
    record_error,
    apply_baggage_to_span,
    record_latency,
    set_attrs,
)

# Use an app-specific meter/tracer namespace
_METER = get_meter('mow.accounts')

# ---- Metrics ----
auth_login_attempts = _METER.create_counter(
    name='mow.auth.login.attempts',
    unit='1',
    description='Total login attempts received by the service.',
)
auth_login_successes = _METER.create_counter(
    name='mow.auth.login.successes',
    unit='1',
    description='Successful logins.',
)
auth_login_failures = _METER.create_counter(
    name='mow.auth.login.failures',
    unit='1',
    description='Failed logins, partitioned by reason.',
)
auth_login_latency_ms = _METER.create_histogram(
    name='mow.auth.login.duration',
    unit='ms',
    description='End-to-end login duration measured at the service boundary.',
)
user_create_counter = _METER.create_counter(
    name='mow.accounts.user_created',
    unit='1',
    description='Number of users created.',
)


# ---- Span helper with app-specific tracer namespace ----
def start_span(name: str, *, attributes: Optional[Dict[str, Any]] = None):
    return _common_span(name, attributes=attributes, tracer_name='mow.accounts')


__all__ = [
    # helpers
    'start_span',
    'set_status_ok',
    'record_error',
    'apply_baggage_to_span',
    'record_latency',
    'set_attrs',
    # metrics
    'auth_login_attempts',
    'auth_login_successes',
    'auth_login_failures',
    'auth_login_latency_ms',
    'user_create_counter',
]
