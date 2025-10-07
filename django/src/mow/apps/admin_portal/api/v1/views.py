from collections import OrderedDict

from rest_framework.views import APIView
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.permissions import IsAuthenticated
from rest_framework.authentication import SessionAuthentication
from rest_framework_simplejwt.authentication import JWTAuthentication
from rest_framework.pagination import LimitOffsetPagination as DRFLimitOffset

from mow.apps.accounts.selectors import user_list
from .permissions import IsAdminRole, IsAdminHost


class LimitOffsetPagination(DRFLimitOffset):
    default_limit = 20
    max_limit = 50

    def get_paginated_response(self, data):
        return Response(
            OrderedDict(
                [
                    ('limit', self.limit),
                    ('offset', self.offset),
                    ('count', self.count),
                    ('next', self.get_next_link()),
                    ('previous', self.get_previous_link()),
                    ('results', data),
                ]
            )
        )


def get_paginated_response(*, pagination_class, serializer_class, queryset, request, view):
    paginator = pagination_class()
    page = paginator.paginate_queryset(queryset, request, view=view)
    if page is not None:
        serializer = serializer_class(page, many=True)
        return paginator.get_paginated_response(serializer.data)
    serializer = serializer_class(queryset, many=True)
    return Response(serializer.data)


# API (one action = one class)
# No business logic should live in APIs
# Keep validation in the service layer


class AdminUserListApi(APIView):
    """
    Admin: List users (read-only)
    - Nested FilterSerializer validates query params.
    - Selector (user_list) performs all filtering & ordering.
    - Explicit pagination helper.
    - Nested OutputSerializer defines response shape.
    """

    authentication_classes = (JWTAuthentication, SessionAuthentication)
    permission_classes = (IsAuthenticated, IsAdminRole, IsAdminHost)

    class FilterSerializer(serializers.Serializer):
        # These should mirror the UserFilter in the selector
        id = serializers.IntegerField(required=False)
        username = serializers.CharField(required=False)
        email = serializers.EmailField(required=False)
        role = serializers.CharField(required=False)
        search = serializers.CharField(required=False)
        # Ordering is passed straight through (e.g. 'username', '-email', 'id')
        ordering = serializers.CharField(required=False)

    class OutputSerializer(serializers.Serializer):
        id = serializers.IntegerField()
        username = serializers.CharField()
        email = serializers.EmailField()
        role = serializers.CharField()

    class Pagination(LimitOffsetPagination):
        default_limit = 20

    serializer_class = OutputSerializer

    def get(self, request):
        fs = self.FilterSerializer(data=request.query_params)
        fs.is_valid(raise_exception=True)

        qs = user_list(filters=fs.validated_data)

        return get_paginated_response(
            pagination_class=self.Pagination,
            serializer_class=self.OutputSerializer,
            queryset=qs,
            request=request,
            view=self,
        )
