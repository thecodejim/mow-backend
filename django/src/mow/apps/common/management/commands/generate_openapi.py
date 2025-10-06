import json
from pathlib import Path
from django.core.management.base import BaseCommand
from django.test import RequestFactory
from drf_spectacular.views import SpectacularAPIView

# run with: python manage.py generate_openapi

# Where to put the files in your repo:
# repo_root/
#   api/
#     openapi-admin.json
#     openapi-volunteer.json
#
OUT_DIR = Path("/api")  # host ./api mounted here
OUT_DIR.mkdir(parents=True, exist_ok=True)

SCHEMAS = [
    ("admin",     "mow.apps.admin_portal.api.v1.urls",     "openapi-admin.json"),
    ("volunteer", "mow.apps.volunteer_portal.api.v1.urls", "openapi-volunteer.json"),
]

class Command(BaseCommand):
    help = "Generate OpenAPI JSON for admin and volunteer APIs into /api/"

    def handle(self, *args, **options):
        rf = RequestFactory()
        for label, urlconf, filename in SCHEMAS:
            view = SpectacularAPIView.as_view(urlconf=urlconf)
            request = rf.get("/schema/")  # path doesn't matter
            response = view(request)
            response.render()  # ensure .content is ready
            data = response.data  # already a dict

            out_path = OUT_DIR / filename
            with out_path.open("w", encoding="utf-8") as fh:
                json.dump(data, fh, ensure_ascii=False, indent=2)

            self.stdout.write(self.style.SUCCESS(f"Wrote {label} schema -> {out_path}"))
