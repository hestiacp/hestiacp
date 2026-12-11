import { showSpinner } from './helpers';

// Passkey (WebAuthn) login on the login page and adding passkeys on the Edit User page.
// The server sends and expects binary values as base64url encoded strings.
export default function handlePasskeys() {
	handlePasskeyLogin();
	handlePasskeyRegistration();
}

// Challenges expire after 10 minutes on the server, options older than this are requested again
const OPTIONS_MAX_AGE = 5 * 60 * 1000;

// Error message sent by the server
class PasskeyRequestError extends Error {}

function passkeysSupported() {
	return (
		window.isSecureContext &&
		typeof window.PublicKeyCredential === 'function' &&
		typeof navigator.credentials?.get === 'function'
	);
}

function bufferToBase64url(buffer) {
	let binary = '';
	for (const byte of new Uint8Array(buffer)) {
		binary += String.fromCharCode(byte);
	}
	return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function base64urlToBuffer(value) {
	const base64 = value.replace(/-/g, '+').replace(/_/g, '/');
	const binary = atob(base64.padEnd(base64.length + ((4 - (base64.length % 4)) % 4), '='));
	return Uint8Array.from(binary, (char) => char.charCodeAt(0)).buffer;
}

// Posts a form to a passkey endpoint and returns the JSON response
async function postPasskeyRequest(url, token, data) {
	const response = await fetch(url, {
		method: 'POST',
		credentials: 'same-origin',
		body: new URLSearchParams({ token, ...data }),
	});

	let result = {};
	try {
		result = await response.json();
	} catch {
		// Not a JSON response, for example a redirect to the login page
	}
	if (!response.ok || result.error) {
		throw new PasskeyRequestError(result.error || '');
	}
	return result;
}

// Requests the options (with a new challenge) of a passkey endpoint. The server only keeps the
// challenge of the latest request, so requests run one after the other and the options of the
// latest one are kept. A challenge can be used for one response only, call clear() after.
function createOptionsStore(url, token) {
	let options = null;
	let queue = Promise.resolve();

	return {
		// Returns the kept options if they are recent enough and renew is false
		get(renew = false) {
			if (!renew && options && Date.now() - options.time < OPTIONS_MAX_AGE) {
				return Promise.resolve(options.publicKey);
			}
			options = null;
			queue = queue
				.catch(() => {})
				.then(() => postPasskeyRequest(url, token, { action: 'options' }))
				.then(({ publicKey }) => {
					options = { publicKey, time: Date.now() };
					return publicKey;
				});
			return queue;
		},
		clear() {
			options = null;
		},
	};
}

// Error message to show, or '' when the user cancelled the browser dialog
function passkeyErrorMessage(error, fallbackMessage) {
	if (error instanceof PasskeyRequestError) {
		return error.message || fallbackMessage;
	}
	if (error.name === 'NotAllowedError' || error.name === 'AbortError') {
		return '';
	}
	return fallbackMessage;
}

function handlePasskeyLogin() {
	const container = document.querySelector('.js-passkey-login');
	if (!container || !passkeysSupported()) {
		return;
	}

	const form = container.closest('form');
	const token = form.querySelector('input[name="token"]').value;
	const errorElement = form.querySelector('.js-passkey-error');
	const button = container.querySelector('button');
	const options = createOptionsStore(container.dataset.url, token);
	let conditionalAvailable = false;
	let abortController = null;
	let renewTimer = null;

	const showError = (message) => {
		errorElement.textContent = message;
		errorElement.classList.toggle('u-hidden', !message);
	};

	// mediation "conditional" offers the passkeys in the autofill of the username field,
	// "optional" opens the passkey dialog of the browser. The button reuses the challenge of
	// the autofill request, so the dialog opens right away (Safari requires that the dialog
	// opens shortly after the click).
	const login = async (mediation, renew = false) => {
		abortController?.abort();
		clearTimeout(renewTimer);
		const controller = new AbortController();
		abortController = controller;

		const publicKey = await options.get(renew);
		if (mediation === 'conditional') {
			// Renew the autofill request before its challenge expires
			renewTimer = setTimeout(() => startConditional(true), OPTIONS_MAX_AGE);
		}
		const credential = await navigator.credentials.get({
			mediation,
			signal: controller.signal,
			publicKey: { ...publicKey, challenge: base64urlToBuffer(publicKey.challenge) },
		});
		clearTimeout(renewTimer);
		if (!credential) {
			return;
		}

		options.clear();
		button.disabled = true;
		try {
			const { response } = credential;
			const result = await postPasskeyRequest(container.dataset.url, token, {
				action: 'verify',
				id: bufferToBase64url(credential.rawId),
				clientDataJSON: bufferToBase64url(response.clientDataJSON),
				authenticatorData: bufferToBase64url(response.authenticatorData),
				signature: bufferToBase64url(response.signature),
				userHandle: response.userHandle ? bufferToBase64url(response.userHandle) : '',
			});
			window.location.href = result.redirect;
		} catch (error) {
			error.afterSelection = true;
			throw error;
		} finally {
			button.disabled = false;
		}
	};

	const handleError = (error, restartConditional) => {
		// A request is aborted when another one starts
		if (error.name === 'AbortError') {
			return;
		}
		showError(passkeyErrorMessage(error, container.dataset.error));
		if (restartConditional) {
			startConditional();
		}
	};

	// After a failed login the autofill is offered again, but not after the options request
	// failed, that would repeat the failing request
	function startConditional(renew = false) {
		if (conditionalAvailable) {
			login('conditional', renew).catch((error) => handleError(error, error.afterSelection));
		}
	}

	container.classList.remove('u-hidden');
	button.addEventListener('click', () => {
		showError('');
		login('optional').catch((error) => handleError(error, true));
	});

	// Without autofill support, request the options in advance for the button
	const conditionalCheck =
		typeof PublicKeyCredential.isConditionalMediationAvailable === 'function'
			? PublicKeyCredential.isConditionalMediationAvailable()
			: Promise.resolve(false);
	conditionalCheck
		.catch(() => false)
		.then((available) => {
			conditionalAvailable = available;
			if (available) {
				startConditional();
			} else {
				options.get().catch(() => {});
			}
		});
}

function handlePasskeyRegistration() {
	const container = document.querySelector('.js-passkey-register');
	if (!container) {
		return;
	}
	if (!passkeysSupported()) {
		document.querySelector('.js-passkey-unsupported')?.classList.remove('u-hidden');
		return;
	}

	const token = container.closest('form').querySelector('input[name="token"]').value;
	const nameInput = container.querySelector('input');
	const button = container.querySelector('.js-passkey-add');
	const errorElement = container.querySelector('.js-passkey-error');
	const { url, redirect } = container.dataset;
	const options = createOptionsStore(url, token);

	const showError = (message) => {
		errorElement.querySelector('p').textContent = message;
		errorElement.classList.toggle('u-hidden', !message);
	};

	const register = async () => {
		const publicKey = await options.get();
		const credential = await navigator.credentials.create({
			publicKey: {
				...publicKey,
				challenge: base64urlToBuffer(publicKey.challenge),
				user: { ...publicKey.user, id: base64urlToBuffer(publicKey.user.id) },
				excludeCredentials: publicKey.excludeCredentials.map((excluded) => ({
					...excluded,
					id: base64urlToBuffer(excluded.id),
				})),
			},
		});

		options.clear();
		await postPasskeyRequest(url, token, {
			action: 'verify',
			name: nameInput.value.trim(),
			clientDataJSON: bufferToBase64url(credential.response.clientDataJSON),
			attestationObject: bufferToBase64url(credential.response.attestationObject),
		});
		showSpinner();
		window.location.href = redirect;
	};

	const startRegistration = () => {
		showError('');
		button.disabled = true;
		register()
			.catch((error) => {
				// The authenticator already holds a passkey of this account (excludeCredentials)
				if (error.name === 'InvalidStateError') {
					showError(container.dataset.errorExists);
				} else {
					showError(passkeyErrorMessage(error, container.dataset.error));
				}
			})
			.finally(() => {
				button.disabled = false;
			});
	};

	container.classList.remove('u-hidden');
	button.addEventListener('click', startRegistration);

	// Enter in the name field adds the passkey instead of saving the user form
	nameInput.addEventListener('keydown', (event) => {
		if (event.key === 'Enter') {
			event.preventDefault();
			startRegistration();
		}
	});

	// Request the options in advance, so the browser dialog opens right after the click
	options.get().catch(() => {});
}
