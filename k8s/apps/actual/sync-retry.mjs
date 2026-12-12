export function withSyncRetry(fetchImpl, serverURL) {
  const endpoint = new URL(serverURL);
  endpoint.pathname = endpoint.pathname.replace(/\/+$/, '') + '/sync/sync';

  return async (input, options) => {
    try {
      return await fetchImpl(input, options);
    } catch (error) {
      if (error?.cause?.code !== 'UND_ERR_SOCKET' || options?.signal?.aborted) throw error;
      // Request objects and streams may have already been consumed.
      if (typeof input !== 'string' && !(input instanceof URL)) throw error;
      const url = new URL(input);
      if (url.origin !== endpoint.origin || url.pathname !== endpoint.pathname) throw error;
      const body = options?.body;
      if (body != null && typeof body !== 'string' &&
          !(body instanceof ArrayBuffer) && !ArrayBuffer.isView(body)) throw error;
      console.log('fetch_retry_stale_socket');
      return fetchImpl(input, options);
    }
  };
}
