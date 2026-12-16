declare module "virtual:assets" {
  const files: Record<string, { type: string; body: string; etag: string } | undefined>;
  export default files;
}
