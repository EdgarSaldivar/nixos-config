{
  # Establish both namespaces and isolation before enabling each writer and
  # its runtime keys in a subsequent release. Never turn these off to roll back:
  # removing objects from a delivered AddOn can prune their state.
  bookorbitEnabled = true;
  pocketIdEnabled = true;
  komgaOidcEnabled = true;
  issuer = "https://id.saldivar.io";
}
