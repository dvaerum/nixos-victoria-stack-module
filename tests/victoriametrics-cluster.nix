{ pkgs, nixosModule }:

let
  cluster = nixosModule.packages.${pkgs.stdenv.hostPlatform.system}.victoriametrics-cluster;
in
{
  cluster-binaries-build-and-report-their-version =
    pkgs.runCommand "cluster-binaries-build-and-report-their-version" { }
      ''
        want=${cluster.version}
        for bin in vminsert vmselect vmstorage vmauth; do
          got=$(${cluster}/bin/$bin -version)
          if [ "$got" != "$want" ]; then
            echo "$bin -version printed '$got', expected '$want'" >&2
            exit 1
          fi
        done
        have=$(ls ${cluster}/bin | tr '\n' ' ')
        if [ "$have" != "vmauth vminsert vmselect vmstorage " ]; then
          echo "unexpected binaries in bin/: $have" >&2
          exit 1
        fi
        touch $out
      '';
}
