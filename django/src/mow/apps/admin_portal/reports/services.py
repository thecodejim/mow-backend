from io import BytesIO

from weasyprint import HTML, CSS
from django.template.loader import render_to_string

from mow.apps.accounts.models import User


def user_report_generate_pdf(*, users: list[User]) -> BytesIO:
    """
    Generate a PDF report of users using WeasyPrint.

    Returns a BytesIO object containing the PDF data.
    """
    html_content = render_to_string('admin_portal/reports/user_report_pdf.html', {
        'users': users
    })

    pdf_file = BytesIO()
    HTML(string=html_content).write_pdf(pdf_file)
    pdf_file.seek(0)

    return pdf_file
