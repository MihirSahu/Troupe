import unittest

from preview_signing import select_identity


class PreviewSigningTests(unittest.TestCase):
    development = "A" * 40
    distribution = "B" * 40
    other = "C" * 40

    def identities(self, *entries):
        return "\n".join(f'  {index}) {fingerprint} "{name}"'
                         for index, (fingerprint, name) in enumerate(entries, 1))

    def test_development_identity_is_preferred_over_distribution(self):
        output = self.identities((self.development, "Apple Development: Fixture (TEAM)"),
                                 (self.distribution, "Developer ID Application: Fixture (TEAM)"))
        self.assertEqual(select_identity(output), self.development)

    def test_developer_id_is_supported_when_no_development_identity_exists(self):
        output = self.identities((self.distribution, "Developer ID Application: Fixture (TEAM)"))
        self.assertEqual(select_identity(output), self.distribution)

    def test_missing_or_ambiguous_identities_never_silently_use_ad_hoc_signing(self):
        for output in ("0 valid identities found", self.identities(
                (self.development, "Apple Development: First (TEAM)"),
                (self.other, "Apple Development: Second (TEAM)"))):
            with self.subTest(output=output), self.assertRaises(ValueError):
                select_identity(output)

    def test_explicit_selection_requires_an_installed_valid_identity(self):
        name = "Apple Development: Fixture (TEAM)"
        output = self.identities((self.development, name))
        self.assertEqual(select_identity(output, self.development.lower()), self.development)
        self.assertEqual(select_identity(output, name), self.development)
        for requested in (self.other, "Apple Development", "-"):
            with self.subTest(requested=requested), self.assertRaises(ValueError):
                select_identity(output, requested)

    def test_revoked_identity_lines_are_not_selected(self):
        output = self.identities((self.development, "Apple Development: Expired (TEAM)")) + " (CSSMERR_TP_CERT_REVOKED)"
        with self.assertRaises(ValueError):
            select_identity(output)
