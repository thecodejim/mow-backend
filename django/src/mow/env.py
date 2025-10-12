"""
Environment configuration using django-environ
This module centralizes all environment variable handling.

Usage:
    from mow.env import env, BASE_DIR
"""

import os
import sys
import environ
import ipaddress
from pathlib import Path

# Build paths inside the project
BASE_DIR = Path(__file__).resolve().parent.parent

# Initialize environ
env = environ.Env(
    # Set default values and casting
    BUILD_TARGET=(str, 'production'),
    # Django
    DEBUG=(bool, False),
    SECRET_KEY=(str, 'change-me-in-production'),
    ALLOWED_HOSTS=(list, ['change-me-in-production']),
    JWT_SIGNING_KEY=(str, 'change-me-in-production'),
    DJANGO_SETTINGS_MODULE=(str, 'mow.settings.prod'),
    POSTGRES_DB=(str, 'change-me-in-production'),
    POSTGRES_HOST=(str, 'change-me-in-production'),
    POSTGRES_PORT=(str, 'change-me-in-production'),
    POSTGRES_USER=(str, 'change-me-in-production'),
    POSTGRES_PASSWORD=(str, 'change-me-in-production'),
    DATABASE_URL=(str, 'change-me-in-production'),
    REDIS_URL=(str, 'change-me-in-production'),
    # Email
    # TODO: set these up once we have email going
    #    EMAIL_BACKEND=(str, 'django.core.mail.backends.console.EmailBackend'),
    #    EMAIL_HOST=(str, 'localhost'),
    #    EMAIL_PORT=(int, 1025),
    #    EMAIL_USE_TLS=(bool, False),
    #    EMAIL_USE_SSL=(bool, False),
    #    EMAIL_HOST_USER=(str, ''),
    #    EMAIL_HOST_PASSWORD=(str, ''),
    #    DEFAULT_FROM_EMAIL=(str, 'noreply@mydomain.com'),
    #    SERVER_EMAIL=(str, 'server@mydomain.com'),
    # Cache
    DISABLE_CACHE_IN_DEV=(bool, True),
    # Logging
    SQL_DEBUG=(bool, False),
    # CORS
    CORS_ALLOW_ALL_ORIGINS=(bool, False),
    CORS_ALLOWED_ORIGINS=(list, []),
    # CSRF
    CSRF_TRUSTED_ORIGINS=(list, []),
    # Health check security
    HEALTH_CHECK_TOKEN=(str, 'change-me-in-production'),
    HEALTH_CHECK_ALLOWED_NETWORKS=(list, []),
    HEALTH_CHECK_ALLOWED_IPS=(list, []),  # Individual IPs
    # AWS infrastructure
    AWS_VPC_CIDR=(str, ''),
    AWS_ALB_SECURITY_GROUP_CIDR=(str, ''),
    AWS_NAT_GATEWAY_IPS=(list, []),
    # Domain Names
    DOMAIN_NAME=(str, ''),
    ADMIN_DOMAIN=(str, ''),
    PORTAL_DOMAIN=(str, ''),
    # Google Maps
    GOOGLE_MAPS_BROWSER_API_KEY=(str, ''),
    GOOGLE_MAPS_SERVER_API_KEY=(str, ''),
)

# Read .env file
# The .env file should be in the project root (same level as manage.py)
# Warning! Docker containers rely on Compose to inject env.
# Running Django locally via manage.py will not read .env.
env_file = BASE_DIR / '.env'
if env_file.exists():
    env.read_env(env_file)

# Export commonly used values as constants for convenience
# This makes imports cleaner: from mow.env import DEBUG, SECRET_KEY

BUILD_TARGET = env('BUILD_TARGET')
DEBUG = env('DEBUG')
SECRET_KEY = env('SECRET_KEY')
ALLOWED_HOSTS = env.list('ALLOWED_HOSTS')
JWT_SIGNING_KEY = env('JWT_SIGNING_KEY')
DATABASE_URL = env('DATABASE_URL')
REDIS_URL = env('REDIS_URL')
SQL_DEBUG = env('SQL_DEBUG')
DOMAIN_NAME = env('DOMAIN_NAME')
ADMIN_DOMAIN = env('ADMIN_DOMAIN')
PORTAL_DOMAIN = env('PORTAL_DOMAIN')
GOOGLE_MAPS_BROWSER_API_KEY = env('GOOGLE_MAPS_BROWSER_API_KEY')
GOOGLE_MAPS_SERVER_API_KEY = env('GOOGLE_MAPS_SERVER_API_KEY')

# Security flags for production
IS_PRODUCTION = env('DJANGO_SETTINGS_MODULE') == 'mow.settings.prod'
IS_DEVELOPMENT = env('DJANGO_SETTINGS_MODULE') == 'mow.settings.dev'
IS_TESTING = 'test' in sys.argv or 'PYTEST_VERSION' in os.environ


# Helper functions
def get_list(env_var: str, default: list = None) -> list:
    """Get a list from environment variable."""
    return env.list(env_var, default=default or [])


def get_bool(env_var: str, default: bool = False) -> bool:
    """Get a boolean from environment variable."""
    return env.bool(env_var, default=default)


def get_int(env_var: str, default: int = 0) -> int:
    """Get an integer from environment variable."""
    return env.int(env_var, default=default)


def get_str(env_var: str, default: str = '') -> str:
    """Get a string from environment variable."""
    return env.str(env_var, default=default)


def _valid_cidr(s: str) -> bool:
    try:
        ipaddress.ip_network(s, strict=False)
        return True
    except ValueError:
        return False


def get_health_check_allowed_networks():
    """
    Build a list of allowed CIDRs/IPs for health checks.
    Invalid/placeholder values are ignored.
    """
    networks = []

    # explicit CIDRs from env (comma-separated)
    for n in env.list('HEALTH_CHECK_ALLOWED_NETWORKS', default=[]):
        n = n.strip()
        if n and n != 'change-me-in-production' and _valid_cidr(n):
            networks.append(n)

    # AWS VPC / ALB CIDRs
    for var in ('AWS_VPC_CIDR', 'AWS_ALB_SECURITY_GROUP_CIDR'):
        v = env(var, default='').strip()
        if v and v != 'change-me-in-production' and _valid_cidr(v):
            networks.append(v)

    # Individual IPs -> /32
    for ip in env.list('HEALTH_CHECK_ALLOWED_IPS', default=[]):
        ip = ip.strip()
        if ip and ip != 'change-me-in-production':
            try:
                ipaddress.ip_address(ip)
                networks.append(f'{ip}/32')
            except ValueError:
                pass

    return networks


# Validation
def validate_production_settings():
    """Validate that production-critical settings are configured."""
    errors = []
    warnings = []

    if IS_PRODUCTION:
        # Critical errors that must be fixed
        if SECRET_KEY == 'change-me-in-production' or len(SECRET_KEY) < 50:
            errors.append('SECRET_KEY must be changed and be at least 50 characters in production')

        if DEBUG:
            errors.append('DEBUG must be False in production')

        if SQL_DEBUG:
            errors.append('SQL_DEBUG must be False in production')

        if not ALLOWED_HOSTS or ALLOWED_HOSTS == ['*'] or 'change-me-in-production' in ALLOWED_HOSTS:
            errors.append('ALLOWED_HOSTS must be set to specific domains in production')

        if 'change-me-in-production' in env('DATABASE_URL', ''):
            errors.append('DATABASE_URL must be changed from default')

        if 'change-me-in-production' in env('REDIS_URL', ''):
            errors.append('REDIS_URL must be changed from default')

        if 'change-me-in-production' in env('HEALTH_CHECK_TOKEN', ''):
            errors.append('HEALTH_CHECK_TOKEN must be changed from default')

        #        if EMAIL_BACKEND == 'django.core.mail.backends.console.EmailBackend':
        #            errors.append("Email backend should not be console in production")

        # Warnings (non-critical but should be addressed)

        if env('CORS_ALLOW_ALL_ORIGINS', False):
            warnings.append('CORS_ALLOW_ALL_ORIGINS is True - consider restricting in production')

        if not get_list('CORS_ALLOWED_ORIGINS', []):
            warnings.append('CORS_ALLOWED_ORIGINS is empty; set trusted frontends')

        if not get_list('CSRF_TRUSTED_ORIGINS', []):
            warnings.append('CSRF_TRUSTED_ORIGINS is empty; set https://admin..., https://portal...')

    if errors:
        raise EnvironmentError('Production configuration errors:\n' + '\n'.join(f'  ✗ {e}' for e in errors))

    if warnings:
        print('Production configuration warnings:')
        for w in warnings:
            print(f'  ⚠ {w}')


# Run validation when module is imported in production
if IS_PRODUCTION:
    validate_production_settings()
