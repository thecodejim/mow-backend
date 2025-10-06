from .base import *
from mow.env import (
    IS_DEVELOPMENT,
    IS_TESTING,
    get_bool,
)

# Always Debug in dev
DEBUG = True


INSTALLED_APPS += ['django_extensions']


# Cache - dev overrides

# Disable caching in development for easier debugging
if get_bool('DISABLE_CACHE_IN_DEV', True):
    CACHES = {
        'default': {
            'BACKEND': 'django.core.cache.backends.dummy.DummyCache',
        }
    }


# Session - dev overrides
SESSION_COOKIE_SECURE = False
SESSION_COOKIE_HTTPONLY = True
SESSION_COOKIE_SAMESITE = "Lax"


# Static files (CSS, JavaScript, Images) - dev overrides
# Use Django's static file serving in development
STATICFILES_STORAGE = 'django.contrib.staticfiles.storage.StaticFilesStorage'


REST_FRAMEWORK['DEFAULT_PERMISSION_CLASSES'] = ['rest_framework.permissions.AllowAny']


# CORS Configuration - dev overrides
# More permissive in development
CORS_ALLOWED_ORIGINS = [
    "http://localhost:3000",
    "http://localhost:8080",
    "http://localhost:8081",
    "http://localhost:8082",
    "http://localhost:8083",
    "http://localhost:8084",
    "http://admin.localhost",
    "http://portal.localhost",
    "https://localhost:3000",
    "https://localhost:8080",
    "https://localhost:8081",
    "https://localhost:8082",
    "https://localhost:8083",
    "https://localhost:8084",
    "https://admin.localhost",
    "https://portal.localhost",
    "https://developer.localhost",
    "https://api.developer.localhost",
]
CORS_ALLOW_ALL_ORIGINS = get_bool('CORS_ALLOW_ALL_ORIGINS', False)


# CSRF Configuration - dev overrides
CSRF_COOKIE_SECURE = False
CSRF_TRUSTED_ORIGINS = [
    "http://localhost",
    "http://*.localhost",
    "http://admin.localhost",
    "http://portal.localhost",
    "https://localhost",
    "https://*.localhost",
    "https://admin.localhost",
    "https://portal.localhost",
]


# Logging - dev overrides
# More verbose in development
LOGGING['root']['level'] = 'DEBUG'
LOGGING['loggers']['django']['level'] = 'DEBUG'
LOGGING['loggers']['apps']['level'] = 'DEBUG'

# SQL query logging in development
if get_bool('SQL_DEBUG', False):
    LOGGING['loggers']['django.db.backends'] = {
        'handlers': ['console'],
        'level': 'DEBUG',
        'propagate': False,
    }


# Email settings - dev overrides

# Email backend for development (uses Mailpit)
# TODO: Do not use Mailpit in prod, use AWS SES
EMAIL_BACKEND = 'django.core.mail.backends.smtp.EmailBackend'
EMAIL_HOST = 'mailpit'
EMAIL_PORT = 1025
EMAIL_USE_TLS = False
EMAIL_USE_SSL = False


# Show development configuration summary
if IS_DEVELOPMENT:
    print("=" * 50)
    print("RUNNING IN DEVELOPMENT MODE")
    print(f"Database: {DATABASES['default']['HOST']}:{DATABASES['default']['PORT']}")
    print(f"Cache: {CACHES['default']['BACKEND']}")
    print(f"SQL Debug: {get_bool('SQL_DEBUG', False)}")
    print("=" * 50)
