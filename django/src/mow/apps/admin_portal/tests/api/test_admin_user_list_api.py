import json
from django.test import TestCase, override_settings
from django.contrib.auth import get_user_model
from django.urls import reverse
from django.conf import settings

from rest_framework.test import APIClient
from rest_framework import status

User = get_user_model()

def given_user(*, username: str, email: str, role: str, password: str = "pass12345") -> User:
    return User.objects.create_user(username=username, email=email, password=password, role=role)

# Build a middleware list WITHOUT the host router (so URLConf doesn't get swapped during tests)
_TEST_MIDDLEWARE = [
    mw for mw in settings.MIDDLEWARE
    if mw != "mow.apps.common.middleware.host_router.HostRouterMiddleware"
]

@override_settings(
    ROOT_URLCONF="mow.apps.admin_portal.urls",  # keep admin portal urlconf active
    ALLOWED_HOSTS=["*"],                        # don’t block our test hosts
    MIDDLEWARE=_TEST_MIDDLEWARE,                # disable HostRouterMiddleware for this class
)
class AdminUserListApiTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.admin_user = given_user(username="admin01", email="admin01@example.com", role="ADMIN")
        cls.vol_user_1 = given_user(username="v_one", email="v1@example.com", role="VOLUNTEER")
        cls.vol_user_2 = given_user(username="v_two", email="v2@example.com", role="VOLUNTEER")

        for i in range(3, 26):
            given_user(username=f"v_{i}", email=f"v{i}@example.com", role="VOLUNTEER")

        cls.list_url = reverse("admin_portal_api_v1:users-list")
        cls.schema_url = reverse("admin_portal_api_v1:schema")
        cls.host_header = {"HTTP_HOST": "admin.localhost"}

    def setUp(self):
        self.client = APIClient()

    # --- Auth / Permissions / Host gating ---

    def test_unauthenticated_is_401(self):
        r = self.client.get(self.list_url, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_401_UNAUTHORIZED)

    def test_wrong_host_is_403(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, HTTP_HOST="portal.localhost")
        self.assertEqual(r.status_code, status.HTTP_403_FORBIDDEN)
        body = r.json()
        self.assertIn("message", body)
        self.assertIn("extra", body)

    def test_non_admin_role_is_403(self):
        self.client.force_authenticate(user=self.vol_user_1)
        r = self.client.get(self.list_url, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_403_FORBIDDEN)
        body = r.json()
        self.assertIn("message", body)
        self.assertIn("extra", body)

    def test_admin_on_admin_host_is_200(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_200_OK)

    # ---------- Pagination contract (Limit/Offset shape) ----------

    def test_pagination_default_limit_20(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_200_OK)
        body = r.json()
        self.assertIn("limit", body)
        self.assertIn("offset", body)
        self.assertIn("count", body)
        self.assertIn("next", body)
        self.assertIn("previous", body)
        self.assertIn("results", body)

        self.assertEqual(body["limit"], 20)
        self.assertEqual(body["offset"], 0)
        self.assertGreaterEqual(body["count"], 1)
        self.assertIsInstance(body["results"], list)
        self.assertLessEqual(len(body["results"]), 20)

    def test_pagination_with_limit_and_offset(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, {"limit": 5, "offset": 5}, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_200_OK)
        body = r.json()
        self.assertEqual(body["limit"], 5)
        self.assertEqual(body["offset"], 5)
        self.assertEqual(len(body["results"]), 5)

    # ---------- Filtering / Search / Ordering ----------

    def test_filter_by_id(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, {"id": self.vol_user_1.id}, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_200_OK)
        ids = [row["id"] for row in r.json()["results"]]
        self.assertEqual(ids, [self.vol_user_1.id])

    def test_filter_by_username_exact(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, {"username": "v_two"}, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_200_OK)
        body = r.json()
        self.assertEqual(len(body["results"]), 1)
        self.assertEqual(body["results"][0]["username"], "v_two")

    def test_filter_by_email_exact(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, {"email": "v1@example.com"}, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_200_OK)
        body = r.json()
        self.assertEqual(len(body["results"]), 1)
        self.assertEqual(body["results"][0]["email"], "v1@example.com")

    def test_search_substring_matches_username_and_email(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, {"search": "v_"}, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_200_OK)
        body = r.json()
        self.assertTrue(body["count"] >= 1)
        usernames = [row["username"] for row in body["results"]]
        self.assertTrue(any("v_" in u for u in usernames))

    def test_ordering_by_username_desc(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, {"ordering": "-username", "limit": 5}, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_200_OK)
        usernames = [row["username"] for row in r.json()["results"]]
        self.assertEqual(usernames, sorted(usernames, reverse=True))

    # ---------- Validation & handler shape ----------

    def test_invalid_email_param_triggers_validation_error_shape(self):
        self.client.force_authenticate(user=self.admin_user)
        r = self.client.get(self.list_url, {"email": "not-an-email"}, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_400_BAD_REQUEST)
        body = r.json()
        self.assertEqual(body.get("message"), "Validation error")
        self.assertIn("fields", body.get("extra", {}))
        self.assertTrue(body["extra"]["fields"])

    # ---------- Schema endpoint ----------

    def test_schema_endpoint_works(self):
        # authenticate so default IsAuthenticated doesn't block us
        self.client.force_authenticate(user=self.admin_user)

        # explicitly request JSON from Spectacular
        r = self.client.get(self.schema_url, {"format": "json"}, **self.host_header)
        self.assertEqual(r.status_code, status.HTTP_200_OK)

        # parse JSON safely
        data = json.loads(r.content.decode("utf-8"))
        self.assertIn("openapi", data)
        self.assertIn("paths", data)
