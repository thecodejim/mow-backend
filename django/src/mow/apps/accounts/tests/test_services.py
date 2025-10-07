from __future__ import annotations

import time
from contextlib import contextmanager

import types
import unittest
from contextlib import ExitStack, nullcontext
from unittest.mock import patch


# Import the module-under-test after we patch what we need in each test.
# We will import inside each test so our patches take effect at import time where needed.


# --------------------------
# Small fakes for telemetry
# --------------------------
class FakeCounter:
    def __init__(self):
        self.calls = []

    def add(self, value: float, attributes=None):
        self.calls.append(('add', float(value), dict(attributes or {})))


class FakeHistogram:
    def __init__(self):
        self.calls = []

    def record(self, value: float, attributes=None):
        self.calls.append(('record', float(value), dict(attributes or {})))


class FakeSpan:
    def __init__(self):
        self.attrs = {}
        self.status = None
        self.exceptions = []

    def set_attribute(self, k, v):
        self.attrs[k] = v

    def set_status(self, status):
        # Store repr to avoid importing otel types
        self.status = (
            'OK' if getattr(status, 'status_code', None) == 1 else 'ERROR',
            getattr(status, 'description', None),
        )

    def record_exception(self, exc):
        self.exceptions.append(exc)


class FakeTelemetryModule(types.SimpleNamespace):
    """
    Mimics mow.apps.accounts.telemetry API so we can monkeypatch it wholesale.
    """

    def __init__(self):
        super().__init__()
        self._span = FakeSpan()
        self.auth_login_attempts = FakeCounter()
        self.auth_login_successes = FakeCounter()
        self.auth_login_failures = FakeCounter()
        self.auth_login_latency_ms = FakeHistogram()
        self.user_create_counter = FakeCounter()

        self.apply_baggage_calls = 0
        self.record_error_calls = []

    # Context manager factory returning a fresh FakeSpan each time
    def start_span(self, name, *, attributes=None):
        return nullcontext(self._span)

    def set_status_ok(self):
        # Mark our span OK; doesn't need to mimic otel types exactly
        self._span.status = ('OK', None)

    def record_error(self, exc: Exception, description=None):
        self.record_error_calls.append((exc, description))

    def apply_baggage_to_span(self):
        self.apply_baggage_calls += 1

    def set_attrs(self, attrs: dict, *, prefix: str = '') -> None:
        for k, v in (attrs or {}).items():
            key = f'{prefix}{k}' if prefix else k
            try:
                self._span.set_attribute(key, v)
            except Exception:
                pass

    def record_latency(self, histogram, *, attributes=None):
        @contextmanager
        def _cm():
            t0 = time.perf_counter()
            try:
                yield
            finally:
                try:
                    histogram.record((time.perf_counter() - t0) * 1000.0, attributes=dict(attributes or {}))
                except Exception:
                    pass

        return _cm()


# --------------------------
# Aux fakes for Django-ish bits we call from services
# --------------------------
class FakeValidationError(Exception):
    pass


class FakeUser:
    def __init__(self, username, email, role):
        self.username = username
        self.email = email
        self.role = role
        self._saved = False
        self._password = None

    def full_clean(self):
        if self.username == 'bad':
            raise FakeValidationError('invalid user')

    def set_password(self, p):
        self._password = p

    def save(self):
        self._saved = True


def make_fake_auth(expected_username='u', expected_password='p', user_role='member'):
    user_obj = FakeUser(expected_username, '', user_role)

    def authenticate(request, username, password):
        if username == expected_username and password == expected_password:
            return user_obj
        return None

    def login(request, user):
        setattr(request, '_logged_in_user', user)

    def logout(request):
        setattr(request, '_logged_out', True)

    return authenticate, login, logout, user_obj


# Simple atomic CM that does nothing
class FakeAtomic:
    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return False


class ServicesTests(unittest.TestCase):
    def test_user_create_success_increments_counter(self):
        with ExitStack() as stack:
            fake_tel = FakeTelemetryModule()

            # Patch validation error & model
            stack.enter_context(patch('mow.apps.accounts.services.ValidationError', FakeValidationError))
            stack.enter_context(patch('mow.apps.accounts.services.User', FakeUser))

            # Patch transaction.atomic
            stack.enter_context(patch('mow.apps.accounts.services.transaction.atomic', return_value=FakeAtomic()))

            # Patch telemetry module the services.py imports
            stack.enter_context(patch('mow.apps.accounts.services.telemetry', fake_tel))

            # Import here to ensure above patches affect the module
            from mow.apps.accounts import services

            user = services.user_create(username='ok', password='pw', email='', role='member')
            self.assertIsInstance(user, FakeUser)
            # Counter recorded once
            self.assertEqual(len(fake_tel.user_create_counter.calls), 1)
            verb, value, attrs = fake_tel.user_create_counter.calls[0]
            self.assertEqual((verb, value), ('add', 1.0))
            self.assertEqual(attrs.get('mow.user.role'), 'member')
            # Span status OK
            self.assertEqual(fake_tel._span.status[0], 'OK')

    def test_user_create_validation_error_marks_error(self):
        with ExitStack() as stack:
            fake_tel = FakeTelemetryModule()

            stack.enter_context(patch('mow.apps.accounts.services.ValidationError', FakeValidationError))
            stack.enter_context(patch('mow.apps.accounts.services.User', FakeUser))
            stack.enter_context(patch('mow.apps.accounts.services.transaction.atomic', return_value=FakeAtomic()))
            stack.enter_context(patch('mow.apps.accounts.services.telemetry', fake_tel))

            from mow.apps.accounts import services

            with self.assertRaises(FakeValidationError):
                services.user_create(username='bad', password='pw', email='', role='member')

            # No increment on failure
            self.assertEqual(len(fake_tel.user_create_counter.calls), 0)
            # Error recorded
            self.assertGreaterEqual(len(fake_tel.record_error_calls), 1)

    def test_user_login_success(self):
        with ExitStack() as stack:
            fake_tel = FakeTelemetryModule()

            # Patch auth funcs
            auth_fn, login_fn, logout_fn, user_obj = make_fake_auth(
                expected_username='u', expected_password='p', user_role='admin'
            )
            stack.enter_context(patch('mow.apps.accounts.services.authenticate', auth_fn))
            stack.enter_context(patch('mow.apps.accounts.services.login', login_fn))
            stack.enter_context(patch('mow.apps.accounts.services.logout', logout_fn))

            # Model, role type, transaction, telemetry, ValidationError
            stack.enter_context(patch('mow.apps.accounts.services.User', FakeUser))
            stack.enter_context(patch('mow.apps.accounts.services.ValidationError', FakeValidationError))
            stack.enter_context(patch('mow.apps.accounts.services.transaction.atomic', return_value=FakeAtomic()))
            stack.enter_context(patch('mow.apps.accounts.services.telemetry', fake_tel))

            from mow.apps.accounts import services

            from django.test import RequestFactory

            rf = RequestFactory()
            request = rf.post('/login/', HTTP_USER_AGENT='test')
            request.META['REMOTE_ADDR'] = '1.2.3.4'

            out = services.user_login(request=request, username='u', password='p', required_role='admin')
            self.assertIs(out, user_obj)

            # attempts + successes + latency recorded
            self.assertEqual(len(fake_tel.auth_login_attempts.calls), 1)
            self.assertEqual(len(fake_tel.auth_login_successes.calls), 1)
            self.assertEqual(len(fake_tel.auth_login_latency_ms.calls), 1)
            # span OK
            self.assertEqual(fake_tel._span.status[0], 'OK')

    def test_user_login_invalid_credentials(self):
        with ExitStack() as stack:
            fake_tel = FakeTelemetryModule()
            auth_fn, login_fn, logout_fn, _ = make_fake_auth(
                expected_username='u', expected_password='p', user_role='member'
            )
            stack.enter_context(patch('mow.apps.accounts.services.authenticate', auth_fn))
            stack.enter_context(patch('mow.apps.accounts.services.login', login_fn))
            stack.enter_context(patch('mow.apps.accounts.services.logout', logout_fn))
            stack.enter_context(patch('mow.apps.accounts.services.User', FakeUser))
            stack.enter_context(patch('mow.apps.accounts.services.ValidationError', FakeValidationError))
            stack.enter_context(patch('mow.apps.accounts.services.transaction.atomic', return_value=FakeAtomic()))
            stack.enter_context(patch('mow.apps.accounts.services.telemetry', fake_tel))

            from mow.apps.accounts import services

            from django.test import RequestFactory

            rf = RequestFactory()
            request = rf.post('/login/', HTTP_USER_AGENT='test')
            request.META['REMOTE_ADDR'] = '1.2.3.4'

            with self.assertRaises(FakeValidationError):
                services.user_login(request=request, username='wrong', password='nope', required_role='member')

            # attempt and failure counted, latency recorded
            self.assertGreaterEqual(len(fake_tel.auth_login_attempts.calls), 1)
            self.assertGreaterEqual(len(fake_tel.auth_login_failures.calls), 1)
            self.assertEqual(len(fake_tel.auth_login_latency_ms.calls), 1)

    def test_user_login_wrong_portal(self):
        with ExitStack() as stack:
            fake_tel = FakeTelemetryModule()
            auth_fn, login_fn, logout_fn, _ = make_fake_auth(
                expected_username='u',
                expected_password='p',
                user_role='member',  # user role that won't match required_role="admin"
            )
            stack.enter_context(patch('mow.apps.accounts.services.authenticate', auth_fn))
            stack.enter_context(patch('mow.apps.accounts.services.login', login_fn))
            stack.enter_context(patch('mow.apps.accounts.services.logout', logout_fn))
            stack.enter_context(patch('mow.apps.accounts.services.User', FakeUser))
            stack.enter_context(patch('mow.apps.accounts.services.ValidationError', FakeValidationError))
            stack.enter_context(patch('mow.apps.accounts.services.transaction.atomic', return_value=FakeAtomic()))
            stack.enter_context(patch('mow.apps.accounts.services.telemetry', fake_tel))

            from mow.apps.accounts import services

            from django.test import RequestFactory

            rf = RequestFactory()
            request = rf.post('/login/', HTTP_USER_AGENT='test')
            request.META['REMOTE_ADDR'] = '1.2.3.4'

            with self.assertRaises(FakeValidationError) as cm:
                services.user_login(request=request, username='u', password='p', required_role='admin')

            # (optional) assert message
            self.assertIn('correct portal', str(cm.exception))

            # counted: attempts + failure(wrong_portal); latency recorded
            self.assertGreaterEqual(len(fake_tel.auth_login_attempts.calls), 1)
            self.assertGreaterEqual(len(fake_tel.auth_login_failures.calls), 1)
            self.assertEqual(len(fake_tel.auth_login_latency_ms.calls), 1)

    def test_user_login_empty_credentials(self):
        with ExitStack() as stack:
            fake_tel = FakeTelemetryModule()
            stack.enter_context(patch('mow.apps.accounts.services.ValidationError', FakeValidationError))
            stack.enter_context(patch('mow.apps.accounts.services.telemetry', fake_tel))

            from mow.apps.accounts import services

            from django.test import RequestFactory

            rf = RequestFactory()
            request = rf.post('/login/', HTTP_USER_AGENT='test')
            request.META['REMOTE_ADDR'] = '1.2.3.4'

            with self.assertRaises(FakeValidationError):
                services.user_login(request=request, username=' ', password='', required_role=None)

            # attempt + failure recorded without touching auth
            self.assertEqual(len(fake_tel.auth_login_attempts.calls), 1)
            self.assertEqual(len(fake_tel.auth_login_failures.calls), 1)

    def test_user_logout(self):
        with ExitStack() as stack:
            fake_tel = FakeTelemetryModule()
            # Only need logout
            _, _, logout_fn, _ = make_fake_auth()
            stack.enter_context(patch('mow.apps.accounts.services.logout', logout_fn))
            stack.enter_context(patch('mow.apps.accounts.services.telemetry', fake_tel))

            from mow.apps.accounts import services

            from django.test import RequestFactory

            rf = RequestFactory()
            request = rf.post('/logout/', HTTP_USER_AGENT='test')
            request.META['REMOTE_ADDR'] = '1.2.3.4'

            services.user_logout(request=request)
            self.assertEqual(fake_tel._span.status[0], 'OK')
            self.assertTrue(getattr(request, '_logged_out', False))


if __name__ == '__main__':
    unittest.main()
