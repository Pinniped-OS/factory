# Signing keys

`cosign.pub` goes here: the public half of the key that CI signs every
published image with. Until it is committed, images publish unsigned and
devices don't check signatures.

Once it is here:

- Every image ships it as `/etc/pki/containers/pinniped-os.pub`, with a
  `policy.json` entry that only accepts signed `ghcr.io/pinniped-os` images.
- The publish job refuses to publish unsigned, and checks each signature
  with this key after signing.

The private key never goes in the repo. It lives in the `SIGNING_SECRET`
repository secret, with its password in `COSIGN_PASSWORD`.
