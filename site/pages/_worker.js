// The public address. The page itself is the Worker `bloodflow-site`.
export default { fetch: (request, env) => env.SITE.fetch(request) };
