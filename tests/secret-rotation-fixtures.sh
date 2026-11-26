# Builds the throwaway sops fixtures of tests/secret-rotation.nix: one age
# identity and one encrypted secrets file per generation. Inputs (env): gens
# = space-separated generation names; for each, <gen>_json = a JSON file of the
# plain secrets, <gen>_cert = a directory holding cert.pem and key.pem.
mkdir "$out"
age-keygen -o "$out/age-key.txt" 2>/dev/null
recipient=$(age-keygen -y "$out/age-key.txt")

for gen in $gens; do
  json=${gen}_json
  cert=${gen}_cert
  jq --rawfile cert "${!cert}/cert.pem" --rawfile key "${!cert}/key.pem" \
    '. + {"syslog-cert": $cert, "syslog-key": $key}' "${!json}" >plain.json
  sops --encrypt --age "$recipient" --input-type json --output-type json \
    plain.json >"$out/$gen.json"
done
