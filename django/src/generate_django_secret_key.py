#!/usr/bin/env python3
"""
Generates a new, random, 50-character secret key suitable for a Django project.
"""

import secrets
import string

# Define the characters to be used in the key, mirroring Django's default set.
# This includes letters (upper and lower), digits, and a specific set of symbols.
alphabet = string.ascii_letters + string.digits + '!@#$%^&*(-_=+);:.?'

# Generate a 50-character random string using the secrets module for cryptographic security.
secret_key = ''.join(secrets.choice(alphabet) for i in range(50))

# Print the key to standard output so it can be easily copied or redirected.
print(secret_key)
