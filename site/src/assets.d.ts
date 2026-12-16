declare module "virtual:assets" {
  const files: Record<string, { type: string; body: string; base64: boolean; etag: string } | undefined>;
  export default files;
}
