from __future__ import annotations

import time
from contextlib import contextmanager
from typing import Any, Dict, Optional

from opentelemetry import baggage, metrics, trace
from opentelemetry.trace import Span, Status, StatusCode


def get_tracer(name: str = "mow") -> trace.Tracer:
    """Use the global OTEL tracer (auto-instrumentation provides the provider)."""
    return trace.get_tracer(name)


def get_meter(name: str = "mow") -> metrics.Meter:
    """Use the global OTEL meter."""
    return metrics.get_meter(name)


@contextmanager
def span(
    name: str,
    *,
    attributes: Optional[Dict[str, Any]] = None,
    tracer_name: str = "mow",
):
    """Start a span with safe defaults."""
    with get_tracer(tracer_name).start_as_current_span(name, attributes=attributes or {}) as s:
        yield s


def set_status_ok(span_obj: Optional[Span] = None) -> None:
    s = span_obj or trace.get_current_span()
    if not s:
        return
    try:
        s.set_status(Status(StatusCode.OK))
    except Exception:
        pass


def record_error(exc: Exception, description: Optional[str] = None, span_obj: Optional[Span] = None) -> None:
    s = span_obj or trace.get_current_span()
    if not s:
        return
    try:
        s.record_exception(exc)
        s.set_status(Status(StatusCode.ERROR, description=str(description) if description else str(exc)))
    except Exception:
        pass


def set_attrs(attrs: Dict[str, Any], *, prefix: str = "") -> None:
    """Set multiple attributes on the current span; values are stringified if needed."""
    s = trace.get_current_span()
    if not s or not attrs:
        return
    for k, v in attrs.items():
        try:
            s.set_attribute(f"{prefix}{k}" if prefix else k, v if isinstance(v, (str, bool, int, float)) else str(v))
        except Exception:
            pass


def apply_baggage_to_span(prefix: str = "baggage.") -> None:
    """Copy current baggage items onto the span as attributes."""
    s = trace.get_current_span()
    if not s:
        return
    try:
        for k, v in (baggage.get_all() or {}).items():
            s.set_attribute(f"{prefix}{k}", str(v))
    except Exception:
        pass


@contextmanager
def record_latency(histogram, *, attributes: Optional[Dict[str, Any]] = None):
    """
    Record duration (ms) into an OTEL histogram with optional attributes.
    Usage:
        with span("op"), record_latency(my_hist, attributes={"foo": "bar"}):
            ...
    """
    t0 = time.perf_counter()
    try:
        yield
    finally:
        try:
            histogram.record((time.perf_counter() - t0) * 1000.0, attributes=attributes or {})
        except Exception:
            pass


__all__ = [
    "get_tracer",
    "get_meter",
    "span",
    "set_status_ok",
    "record_error",
    "set_attrs",
    "apply_baggage_to_span",
    "record_latency",
]
