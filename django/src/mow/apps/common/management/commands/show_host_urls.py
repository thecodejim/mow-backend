from importlib import import_module
from django.core.management.base import BaseCommand
from django.urls import get_resolver, URLPattern, URLResolver

from mow.apps.common.middleware.host_router import PORTAL_HOSTS


def iter_patterns(patterns, prefix=''):
    for p in patterns:
        if isinstance(p, URLPattern):
            name = p.name or ''
            yield f'{prefix}{p.pattern}', name, getattr(p.callback, '__module__', '')
        elif isinstance(p, URLResolver):
            new_prefix = f'{prefix}{p.pattern}'
            yield from iter_patterns(p.url_patterns, prefix=new_prefix)


class Command(BaseCommand):
    help = 'Show URLs for each host-specific urlconf configured in PORTAL_HOSTS'

    def handle(self, *args, **opts):
        for host, urlconf_path in PORTAL_HOSTS.items():
            self.stdout.write(self.style.MIGRATE_HEADING(f'\n[{host}] {urlconf_path}'))
            # import to ensure module is loaded
            import_module(urlconf_path)
            resolver = get_resolver(urlconf_path)
            for pattern, name, view in iter_patterns(resolver.url_patterns):
                self.stdout.write(f'{pattern}\t{name}\t{view}')
