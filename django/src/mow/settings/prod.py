from .base import *
from mow.env import (
    env,
    IS_PRODUCTION,
    validate_production_settings,
    get_bool,
    get_int,
    get_list,
)

# TODO: consider compressing static files in prod

# Validate production config on import
validate_production_settings()


# Never Debug in prod
DEBUG = False


# Cache disabled in dev, so add this in prod only
INSTALLED_APPS += ['health_check.cache']


# Database - prod overrides
DATABASES['default']['OPTIONS'].update(
    {
        'connect_timeout': 10,
        'options': '-c statement_timeout=30000',  # 30s statement timeout
    }
)


# Cache - prod overrides
CACHES['default']['TIMEOUT'] = get_int('CACHE_TTL', 300)  # 5 minutes default

# Session - prod overrides
SESSION_ENGINE = 'django.contrib.sessions.backends.cache'
SESSION_CACHE_ALIAS = 'default'

SESSION_COOKIE_SECURE = True
SESSION_COOKIE_HTTPONLY = True

# INFO: This may break cross-site flows - may need to tune in prod
SESSION_COOKIE_SAMESITE = 'Strict'


# Password validation - prod overrides
# Require strong passwords in production
AUTH_PASSWORD_VALIDATORS = [
    {'NAME': 'django.contrib.auth.password_validation.UserAttributeSimilarityValidator'},
    {'NAME': 'django.contrib.auth.password_validation.MinimumLengthValidator', 'OPTIONS': {'min_length': 12}},
    {'NAME': 'django.contrib.auth.password_validation.CommonPasswordValidator'},
    {'NAME': 'django.contrib.auth.password_validation.NumericPasswordValidator'},
]


# Static files (CSS, JavaScript, Images) - prod overrides
# Use Django's manifest static file serving in production for cache-busting
STATICFILES_STORAGE = 'django.contrib.staticfiles.storage.ManifestStaticFilesStorage'


# REST Framework Configuration - prod overrides
REST_FRAMEWORK['DEFAULT_PERMISSION_CLASSES'] = [
    'rest_framework.permissions.IsAuthenticated',
]
REST_FRAMEWORK['DEFAULT_RENDERER_CLASSES'] = [
    'rest_framework.renderers.JSONRenderer',  # No browsable API in production
]

# Rate limiting
REST_FRAMEWORK['DEFAULT_THROTTLE_RATES'] = {
    'anon': env('RATELIMIT_ANON_PROD', '60/hour'),
    'user': env('RATELIMIT_USER_PROD', '1000/hour'),
}


# CORS Configuration - prod overrides
CORS_ALLOWED_ORIGINS = appenv.env.get_list('CORS_ALLOWED_ORIGINS', default=[])


# CSRF Configuration - prod overrides
CSRF_COOKIE_SECURE = True
CSRF_TRUSTED_ORIGINS = get_list('CSRF_TRUSTED_ORIGINS', default=[])
CSRF_USE_SESSIONS = False

# Additional production security settings

SECURE_REFERRER_POLICY = 'same-origin'  # This should already be default be let's be explicit
SECURE_CROSS_ORIGIN_OPENER_POLICY = 'same-origin'  # This should already be default be let's be explicit
SECURE_SSL_REDIRECT = True

# Warning: Setting these incorrectly can irreversibly (for some time) break your site.
# Read the HTTP Strict Transport Security documentation first.
# https://docs.djangoproject.com/en/5.2/ref/middleware/#http-strict-transport-security
# TODO: enable these once we are sure https works correctly
# SECURE_HSTS_SECONDS = get_int('SECURE_HSTS_SECONDS', 31536000)  # 1 year
# SECURE_HSTS_INCLUDE_SUBDOMAINS = get_bool('SECURE_HSTS_INCLUDE_SUBDOMAINS', True)
SECURE_HSTS_PRELOAD = get_bool('SECURE_HSTS_PRELOAD', False)

SECURE_CONTENT_TYPE_NOSNIFF = True
SECURE_BROWSER_XSS_FILTER = True  # Legacy but still useful for older browsers

# Modifying this setting can compromise your site’s security.
# Ensure you fully understand your setup before changing it.
# https://docs.djangoproject.com/en/5.2/ref/settings/#secure-proxy-ssl-header
# Caddy terminates TLS and inserts this header.
SECURE_PROXY_SSL_HEADER = ('HTTP_X_FORWARDED_PROTO', 'https')
USE_X_FORWARDED_HOST = True

# Clickjacking
X_FRAME_OPTIONS = 'DENY'  # This should already be default be let's be explicit


# Logging - prod overrides
LOGGING['handlers']['console']['formatter'] = 'json'  # JSON logs for production


# Email settings - prod overrides

# Email backend for prod (uses gmail)

EMAIL_BACKEND = 'django.core.mail.backends.smtp.EmailBackend'
EMAIL_HOST = 'smtp.gmail.com'
EMAIL_PORT = 587
EMAIL_USE_TLS = True
EMAIL_USE_SSL = False
EMAIL_HOST_USER = env('EMAIL_HOST_USER', default='')
EMAIL_HOST_PASSWORD = env('EMAIL_HOST_PASSWORD', default='')
DEFAULT_FROM_EMAIL = env('DEFAULT_FROM_EMAIL', default='')
SERVER_EMAIL = env('SERVER_EMAIL', default='')


# Show production configuration summary
if IS_PRODUCTION:
    print('=' * 50)
    print('RUNNING IN PRODUCTION MODE')
    print(f'Allowed hosts: {ALLOWED_HOSTS}')
    print('Security headers enabled')
    print('=' * 50)
