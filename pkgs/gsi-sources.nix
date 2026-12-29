{ pkgs }:

# Catalogue declaratif des images GSI amont (evalue paresseusement uniquement sur *-gsi-upstream)
{
  arm64_bvN = pkgs.fetchurl {
    name = "aosp-arm64-ab-vanilla-16.0-20250625.img.xz";
    url = "https://github.com/ponces/treble_aosp/releases/download/v2025.06.25/aosp-arm64-ab-vanilla-16.0-20250625.img.xz";
    sha256 = "f3abc15e85fb3d8050881c0710259f8e12baf8fd5cf05598e672073b7816c831";
  };
}
