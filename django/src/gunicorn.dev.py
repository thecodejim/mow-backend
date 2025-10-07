import os


# Set gunicorn logger to django logger
from logging.config import dictConfig
from django.conf import settings

# Ensure that Django's settings are loaded.
from django.core.wsgi import get_wsgi_application

application = get_wsgi_application()

# Get the logging config from Django settings
LOGGING_CONFIG = settings.LOGGING

# Add Gunicorn's loggers to the Django LOGGING config
LOGGING_CONFIG['loggers']['gunicorn.error'] = {
    'level': 'INFO',
    'handlers': ['console'],
    'propagate': False,
}
LOGGING_CONFIG['loggers']['gunicorn.access'] = {
    'level': 'INFO',
    'handlers': ['console'],
    'propagate': False,
}

# Apply the config
dictConfig(LOGGING_CONFIG)


bind = '0.0.0.0:8000'
workers = int(os.getenv('GUNICORN_WORKERS', '3'))
worker_class = 'sync'
threads = int(os.getenv('GUNICORN_THREADS', '1'))

preload_app = False
reload = True
timeout = 60
graceful_timeout = 30
keepalive = 5

# recycle workers disabled in dev
max_requests = 0
max_requests_jitter = 0

# Trust X-Forwarded-* from the reverse proxy in dev only!
forwarded_allow_ips = '*'
