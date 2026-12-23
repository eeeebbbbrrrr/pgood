# proves: 00 sections 2.1, 5.2 and 6.1: packages may share a namespace, but not a name in it; the intrinsic behind slices is closed to user packages
# needs: blood
runs "two packages declare names in one namespace, and see each other's" blood check .
echo 'pub struct Error { pub text: str }' >> two/src/b.blood
rejects "the same name twice is refused" duplicate_definition blood check .
sed 's/src: "src"/src: "src", ffi: Ffi {}/' two/package.blood > p; mv p two/package.blood
intrinsic() { printf 'namespace pgood\nfn view(p: std.ffi.Ptr<u8>, n: u64) -> [u8] = @intrinsic("rt_slice_from_parts")\n' > two/src/b.blood; blood check .; }
rejects "a package with ffi still cannot use std's own slice constructor" "@intrinsic is written only in the std or compiler realm" intrinsic
