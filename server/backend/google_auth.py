"""Verifies Google ID tokens against Google's published signing keys."""
import jwt

ISSUERS = ["https://accounts.google.com", "accounts.google.com"]


class GoogleVerifier:
    def __init__(self, client_id: str):
        self.client_id = client_id
        self._keys = jwt.PyJWKClient("https://www.googleapis.com/oauth2/v3/certs", timeout=5)

    def email(self, id_token: str) -> str:
        """The verified email in the token. Raises jwt.PyJWTError if it isn't valid."""
        claims = jwt.decode(
            id_token,
            self._keys.get_signing_key_from_jwt(id_token).key,
            algorithms=["RS256"],
            audience=self.client_id,
            issuer=ISSUERS,
            leeway=10,
            options={"require": ["exp", "aud", "iss", "email"]},
        )
        if claims.get("email_verified") is not True:
            raise jwt.InvalidTokenError("email is not verified")
        return claims["email"]
