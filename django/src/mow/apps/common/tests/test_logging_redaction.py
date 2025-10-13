import io
import logging
import unittest

from django.test import SimpleTestCase
from mow.apps.common.logging_filters import RedactGoogleKeyFilter


class RedactGoogleKeyFilterTests(SimpleTestCase):
    def setUp(self):
        self.filter = RedactGoogleKeyFilter()

    def test_redacts_in_message_args_and_extra(self):
        # 1) message template contains key
        rec1 = logging.LogRecord(
            name='test',
            level=logging.INFO,
            pathname=__file__,
            lineno=10,
            msg='GET https://maps.googleapis.com/maps/api/geocode/json?address=X&key=AIzaSySecret123&foo=bar',
            args=(),
            exc_info=None,
        )
        # add an extra field that also contains a key
        rec1.url = 'https://example.com/?api_key=AbCdEf123'
        self.filter.filter(rec1)
        self.assertIn('key=REDACTED', rec1.msg)
        self.assertNotIn('AIzaSySecret123', rec1.msg)
        self.assertIn('api_key=REDACTED', rec1.url)

        # 2) %-style tuple args
        rec2 = logging.LogRecord(
            name='test',
            level=logging.WARNING,
            pathname=__file__,
            lineno=20,
            msg='url=%s',
            args=('https://maps.googleapis.com/?key=AIzaTuplArg',),
            exc_info=None,
        )
        self.filter.filter(rec2)
        # The filter mutates args; format the record to check final string
        out2 = rec2.msg % rec2.args
        self.assertIn('key=REDACTED', out2)
        self.assertNotIn('AIzaTuplArg', out2)

        # 3) %-style dict args
        rec3 = logging.LogRecord(
            name='test',
            level=logging.INFO,
            pathname=__file__,
            lineno=30,
            msg='url=%(u)s query=%(q)s',
            args={
                'u': 'https://foo/?key=AIzaDictArg',
                'q': 'api_key=Abc123',
            },
            exc_info=None,
        )
        self.filter.filter(rec3)
        out3 = rec3.msg % rec3.args
        self.assertIn('key=REDACTED', out3)
        self.assertIn('key=REDACTED', out3)
        self.assertNotIn('AIzaDictArg', out3)
        self.assertNotIn('Abc123', out3)

        # 4) Authorization header pattern
        rec4 = logging.LogRecord(
            name='test',
            level=logging.INFO,
            pathname=__file__,
            lineno=40,
            msg='Authorization: Bearer supersecrettoken123',
            args=(),
            exc_info=None,
        )
        self.filter.filter(rec4)
        self.assertEqual(rec4.msg, 'Authorization: Bearer REDACTED')

    def test_integration_with_handler_and_formatter(self):
        stream = io.StringIO()
        handler = logging.StreamHandler(stream)
        handler.addFilter(RedactGoogleKeyFilter())
        handler.setFormatter(logging.Formatter('%(levelname)s %(message)s'))

        logger = logging.getLogger('redaction_test_logger')
        # ensure isolation
        orig_level = logger.level
        orig_handlers = list(logger.handlers)
        logger.handlers = [handler]
        logger.setLevel(logging.INFO)
        try:
            logger.info(
                'calling %s',
                'https://maps.googleapis.com/maps/api/geocode/json?key=AIzaFromLogger',
            )
            handler.flush()
            output = stream.getvalue()
            self.assertIn('key=REDACTED', output)
            self.assertNotIn('AIzaFromLogger', output)
        finally:
            logger.handlers = orig_handlers
            logger.setLevel(orig_level)


if __name__ == '__main__':
    unittest.main()
