import localforage from 'localforage';

const cryptoStore = localforage.createInstance({
  name: 'MELØPlayer',
  storeName: 'crypto_keys',
});

const KEY_NAME = 'master_download_key';

/**
 * Generates or loads the persistent AES-GCM key from IndexedDB.
 */
export async function generateOrLoadKey(): Promise<CryptoKey> {
  const existingKey = await cryptoStore.getItem<CryptoKey>(KEY_NAME);
  if (existingKey) {
    return existingKey;
  }

  const newKey = await window.crypto.subtle.generateKey(
    {
      name: 'AES-GCM',
      length: 256,
    },
    true, // extractable
    ['encrypt', 'decrypt']
  );

  await cryptoStore.setItem(KEY_NAME, newKey);
  return newKey;
}

/**
 * Encrypts a Blob using AES-GCM. 
 * Prepends a 12-byte IV to the final Blob.
 */
export async function encryptBlob(blob: Blob, key: CryptoKey): Promise<Blob> {
  const arrayBuffer = await blob.arrayBuffer();
  const iv = window.crypto.getRandomValues(new Uint8Array(12));

  const encryptedBuffer = await window.crypto.subtle.encrypt(
    {
      name: 'AES-GCM',
      iv: iv,
    },
    key,
    arrayBuffer
  );

  // Combine IV and Encrypted Data
  const combinedBlob = new Blob([iv, encryptedBuffer], { type: 'application/octet-stream' });
  return combinedBlob;
}

/**
 * Decrypts a previously encrypted Blob (extracting the 12-byte IV first).
 */
export async function decryptBlob(blob: Blob, key: CryptoKey): Promise<Blob> {
  const arrayBuffer = await blob.arrayBuffer();
  
  // Extract IV (first 12 bytes) and ciphertext (the rest)
  const iv = arrayBuffer.slice(0, 12);
  const ciphertext = arrayBuffer.slice(12);

  const decryptedBuffer = await window.crypto.subtle.decrypt(
    {
      name: 'AES-GCM',
      iv: new Uint8Array(iv),
    },
    key,
    ciphertext
  );

  // Return the original blob format (audio)
  return new Blob([decryptedBuffer], { type: 'audio/mpeg' }); // assuming mpeg or let audio element infer
}
