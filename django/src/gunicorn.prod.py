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
    'level': 'WARNING',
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

preload_app = True
reload = False
timeout = 30
graceful_timeout = 30
keepalive = 5

# recycle workers to mitigate leaks
max_requests = int(os.getenv('GUNICORN_MAX_REQUESTS', '2000'))
max_requests_jitter = int(os.getenv('GUNICORN_MAX_REQUESTS_JITTER', '200'))

# Trust headers only from our reverse proxy, Caddy.
# In a Docker network, Gunicorn can resolve the service name "caddy"
forwarded_allow_ips = 'caddy'
