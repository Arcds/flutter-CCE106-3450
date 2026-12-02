/**
 * Phase 3 emulator checks: rules, callables, Storage and open-play capacity.
 *
 * Run with:
 *   firebase emulators:exec --only auth,firestore,functions,storage \
 *     "node tools/seed/seed.mjs && node tools/verify/phase3.mjs"
 *
 * This script only talks to 127.0.0.1 emulators.
 */
const projectId = 'cce106-finalproject-4c95e';
const authBase = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1';
const firestoreBase = `http://127.0.0.1:8081/v1/projects/${projectId}/databases/(default)/documents`;
const functionsBase = `http://127.0.0.1:5001/${projectId}/asia-southeast1`;
const storageBase = `http://127.0.0.1:9199/v0/b/${projectId}.firebasestorage.app/o`;
const apiKey = 'demo-key';

let passed = 0;
let failed = 0;

function check(name, condition, detail = '') {
  if (condition) {
    passed += 1;
    console.log(`PASS ${name}`);
  } else {
    failed += 1;
    console.error(`FAIL ${name}${detail ? `: ${detail}` : ''}`);
  }
}

async function signIn(email, password) {
  const response = await fetch(
    `${authBase}/accounts:signInWithPassword?key=${apiKey}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password, returnSecureToken: true }),
    }
  );
  const body = await response.json();
  if (!response.ok) {
    throw new Error(`Sign in failed for ${email}: ${JSON.stringify(body)}`);
  }
  return body.idToken;
}

function authHeaders(token, extra = {}) {
  return token
    ? { Authorization: `Bearer ${token}`, ...extra }
    : { ...extra };
}

async function firestoreGet(path, token) {
  return fetch(`${firestoreBase}/${path}`, {
    headers: authHeaders(token),
  });
}

async function firestoreJson(path, token) {
  const response = await firestoreGet(path, token);
  if (!response.ok) {
    throw new Error(`GET ${path} failed: ${response.status}`);
  }
  return response.json();
}

async function firestorePatch(path, token, fields) {
  return fetch(`${firestoreBase}/${path}`, {
    method: 'PATCH',
    headers: authHeaders(token, { 'Content-Type': 'application/json' }),
    body: JSON.stringify({ fields }),
  });
}

async function firestoreRunQuery(query, token) {
  const response = await fetch(`${firestoreBase}:runQuery`, {
    method: 'POST',
    headers: authHeaders(token, { 'Content-Type': 'application/json' }),
    body: JSON.stringify({ structuredQuery: query }),
  });
  let body = null;
  try {
    body = await response.json();
  } catch {
    body = null;
  }
  return { status: response.status, body };
}

async function callable(name, token, data) {
  const response = await fetch(`${functionsBase}/${name}`, {
    method: 'POST',
    headers: authHeaders(token, { 'Content-Type': 'application/json' }),
    body: JSON.stringify({ data }),
  });
  let body = null;
  try {
    body = await response.json();
  } catch {
    body = null;
  }
  return { status: response.status, body };
}

function callableOk(result) {
  return (
    result.status === 200 &&
    result.body !== null &&
    Object.prototype.hasOwnProperty.call(result.body, 'result')
  );
}

function callableFailed(result) {
  return !callableOk(result);
}

function callableMessage(result) {
  return result.body?.error?.message ?? JSON.stringify(result.body);
}

function stringField(body, key) {
  return body?.fields?.[key]?.stringValue;
}

function isNullField(body, key) {
  return body?.fields?.[key]?.nullValue !== undefined;
}

function arrayField(body, key) {
  return body?.fields?.[key]?.arrayValue?.values ?? [];
}

async function storageUpload(path, token, contentType = 'image/jpeg') {
  const response = await fetch(
    `${storageBase}?name=${encodeURIComponent(path)}`,
    {
      method: 'POST',
      headers: authHeaders(token, { 'Content-Type': contentType }),
      body: 'not-a-real-jpeg',
    }
  );
  return response.status;
}

async function storageDownload(path, token) {
  const response = await fetch(
    `${storageBase}/${encodeURIComponent(path)}?alt=media`,
    { headers: authHeaders(token) }
  );
  return response.status;
}

function dateKey(date) {
  return new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Manila',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).format(date);
}

function addDays(date, days) {
  return new Date(date.getTime() + days * 24 * 60 * 60 * 1000);
}

function queryResultDocs(result) {
  return (result.body ?? [])
    .map((entry) => entry.document)
    .filter((document) => document !== undefined);
}

function checkInFields(bookingId, staffId, deviceId, scannedAt) {
  return {
    bookingId: { stringValue: bookingId },
    staffId: { stringValue: staffId },
    deviceId: { stringValue: deviceId },
    scannedAt: { timestampValue: scannedAt.toISOString() },
    result: { stringValue: 'valid' },
  };
}

async function waitForBooking(token, facilityId, bookingId, predicate) {
  const deadline = Date.now() + 20000;
  while (Date.now() < deadline) {
    const booking = await firestoreJson(
      `venues/${facilityId}/bookings/${bookingId}`,
      token
    );
    if (predicate(booking)) return booking;
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  return null;
}

async function waitForCheckIn(token, facilityId, checkInId, predicate) {
  const deadline = Date.now() + 20000;
  while (Date.now() < deadline) {
    const doc = await firestoreJson(
      `venues/${facilityId}/checkIns/${checkInId}`,
      token
    );
    if (predicate(doc)) return doc;
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  return null;
}

async function main() {
  const player = await signIn('player@courtflow.demo', 'courtflow123');
  const staff = await signIn('staff@courtflow.demo', 'courtflow123');
  const tomorrow = dateKey(addDays(new Date(), 1));

  // -------------------------------------------------------------------------
  // Firestore rules and collection-group reads used by the app
  // -------------------------------------------------------------------------
  check(
    'player reads a public venue',
    (await firestoreGet('venues/davao-pickleball-club', player)).status === 200
  );
  check(
    'unauthenticated visitor reads a public venue',
    (await firestoreGet('venues/davao-pickleball-club', '')).status === 200
  );
  check(
    'player cannot read a private venue',
    (await firestoreGet('venues/toril-indoor-courts', player)).status === 403
  );
  check(
    'staff reads a managed venue',
    (await firestoreGet('venues/davao-pickleball-club', staff)).status === 200
  );
  check(
    'staff cannot read a venue they do not manage',
    (await firestoreGet('venues/toril-indoor-courts', staff)).status === 403
  );
  check(
    'player reads their own booking',
    (
      await firestoreGet(
        'venues/matina-smash-courts/bookings/bk_player_ewallet',
        player
      )
    ).status === 200
  );
  check(
    'player cannot read another player booking',
    (
      await firestoreGet(
        'venues/davao-pickleball-club/bookings/bk_review',
        player
      )
    ).status === 403
  );
  check(
    'staff reads bookings in their club',
    (
      await firestoreGet(
        'venues/davao-pickleball-club/bookings/bk_review',
        staff
      )
    ).status === 200
  );
  check(
    'player cannot write a slot',
    (
      await firestorePatch(
        `venues/davao-pickleball-club/courts/c1/slots/${tomorrow}_10`,
        player,
        { status: { stringValue: 'available' } }
      )
    ).status === 403
  );
  check(
    'player cannot write a booking',
    (
      await firestorePatch(
        'venues/matina-smash-courts/bookings/bk_player_ewallet',
        player,
        { status: { stringValue: 'verified' } }
      )
    ).status === 403
  );

  const playerBookingsQuery = await firestoreRunQuery(
    {
      from: [{ collectionId: 'bookings', allDescendants: true }],
      where: {
        fieldFilter: {
          field: { fieldPath: 'playerId' },
          op: 'EQUAL',
          value: { stringValue: 'player-demo' },
        },
      },
      orderBy: [{ field: { fieldPath: 'createdAt' }, direction: 'DESCENDING' }],
    },
    player
  );
  check(
    'collection-group player bookings query is allowed',
    playerBookingsQuery.status === 200 &&
      queryResultDocs(playerBookingsQuery).length > 0,
    `status ${playerBookingsQuery.status}`
  );

  const facilitySlotsQuery = await firestoreRunQuery(
    {
      from: [{ collectionId: 'slots', allDescendants: true }],
      where: {
        compositeFilter: {
          op: 'AND',
          filters: [
            {
              fieldFilter: {
                field: { fieldPath: 'facilityId' },
                op: 'EQUAL',
                value: { stringValue: 'matina-smash-courts' },
              },
            },
            {
              fieldFilter: {
                field: { fieldPath: 'date' },
                op: 'GREATER_THAN_OR_EQUAL',
                value: { stringValue: tomorrow },
              },
            },
            {
              fieldFilter: {
                field: { fieldPath: 'date' },
                op: 'LESS_THAN_OR_EQUAL',
                value: { stringValue: tomorrow },
              },
            },
          ],
        },
      },
    },
    player
  );
  check(
    'collection-group facility slot query is allowed',
    facilitySlotsQuery.status === 200 &&
      queryResultDocs(facilitySlotsQuery).length > 0,
    `status ${facilitySlotsQuery.status}`
  );

  const staffBookingsQuery = await firestoreRunQuery(
    {
      from: [{ collectionId: 'bookings', allDescendants: true }],
      where: {
        fieldFilter: {
          field: { fieldPath: 'playerId' },
          op: 'EQUAL',
          value: { stringValue: 'staff-demo' },
        },
      },
      orderBy: [{ field: { fieldPath: 'createdAt' }, direction: 'DESCENDING' }],
    },
    staff
  );
  check(
    'staff collection-group booking query is allowed even when empty',
    staffBookingsQuery.status === 200 &&
      queryResultDocs(staffBookingsQuery).length === 0,
    `status ${staffBookingsQuery.status}`
  );

  const directoryQuery = await firestoreRunQuery(
    {
      from: [{ collectionId: 'venues' }],
      where: {
        fieldFilter: {
          field: { fieldPath: 'publicDirectoryVisible' },
          op: 'EQUAL',
          value: { booleanValue: true },
        },
      },
    },
    player
  );
  check(
    'public venue directory query is allowed',
    directoryQuery.status === 200 && queryResultDocs(directoryQuery).length > 0,
    `status ${directoryQuery.status}`
  );

  const staffBookingList = await fetch(
    `${firestoreBase}/venues/davao-pickleball-club/bookings?pageSize=100`,
    { headers: authHeaders(staff) }
  );
  check(
    'staff venue booking list is allowed',
    staffBookingList.status === 200,
    `status ${staffBookingList.status}`
  );

  // -------------------------------------------------------------------------
  // Callables: auth, pricing, conflict, online payment
  // -------------------------------------------------------------------------
  const unauthenticated = await callable('reserveSlot', '', {
    facilityId: 'matina-smash-courts',
    courtId: 'm2',
    date: tomorrow,
    startHour: 10,
    durationHours: 1,
    paymentMethod: 'online',
  });
  check(
    'unauthenticated callable is rejected',
    callableFailed(unauthenticated),
    callableMessage(unauthenticated)
  );

  const reserved = await callable('reserveSlot', player, {
    facilityId: 'matina-smash-courts',
    courtId: 'm2',
    date: tomorrow,
    startHour: 10,
    durationHours: 2,
    paymentMethod: 'online',
  });
  const reservation = reserved.body?.result;
  check(
    'reserveSlot holds two hours and prices on the server',
    callableOk(reserved) &&
      reservation?.totalFee === 600 &&
      typeof reservation?.bookingId === 'string',
    callableMessage(reserved)
  );

  const conflict = await callable('reserveSlot', player, {
    facilityId: 'matina-smash-courts',
    courtId: 'm2',
    date: tomorrow,
    startHour: 10,
    durationHours: 1,
    paymentMethod: 'online',
  });
  check(
    'second reservation for the same slot is rejected',
    callableFailed(conflict),
    callableMessage(conflict)
  );

  const raceResults = await Promise.all([
    callable('reserveSlot', player, {
      facilityId: 'matina-smash-courts',
      courtId: 'm2',
      date: tomorrow,
      startHour: 14,
      durationHours: 1,
      paymentMethod: 'online',
    }),
    callable('reserveSlot', staff, {
      facilityId: 'matina-smash-courts',
      courtId: 'm2',
      date: tomorrow,
      startHour: 14,
      durationHours: 1,
      paymentMethod: 'online',
    }),
  ]);
  const raceWinners = raceResults.filter(callableOk);
  check(
    'simultaneous reservations produce exactly one hold',
    raceWinners.length === 1,
    raceResults.map(callableMessage).join(' / ')
  );

  if (raceWinners.length === 1) {
    const winningBookingId = raceWinners[0].body.result.bookingId;
    const raceSlot = await firestoreJson(
      `venues/matina-smash-courts/courts/m2/slots/${tomorrow}_14`,
      player
    );
    check(
      'the winning reservation owns the raced slot',
      stringField(raceSlot, 'status') === 'held' &&
        stringField(raceSlot, 'bookingId') === winningBookingId,
      JSON.stringify(raceSlot.fields)
    );
  }

  if (reservation?.bookingId) {
    const paid = await callable('completeMockPayment', player, {
      facilityId: 'matina-smash-courts',
      bookingId: reservation.bookingId,
    });
    check('completeMockPayment succeeds', callableOk(paid), callableMessage(paid));

    const booking = await firestoreJson(
      `venues/matina-smash-courts/bookings/${reservation.bookingId}`,
      player
    );
    check(
      'online payment leaves the booking verified with no hold',
      stringField(booking, 'status') === 'verified' &&
        isNullField(booking, 'holdExpiresAt'),
      JSON.stringify(booking.fields?.status)
    );

    for (const hour of [10, 11]) {
      const slot = await firestoreJson(
        `venues/matina-smash-courts/courts/m2/slots/${tomorrow}_${hour}`,
        player
      );
      check(
        `online payment reserves slot ${hour}:00`,
        stringField(slot, 'status') === 'reserved' &&
          stringField(slot, 'bookingId') === reservation.bookingId &&
          isNullField(slot, 'holdExpiresAt'),
        JSON.stringify(slot.fields)
      );
    }

    const qrToken = stringField(booking, 'qrToken');
    check(
      'online payment issues a signed QR token',
      typeof qrToken === 'string' && qrToken.split('.').length === 2,
      JSON.stringify(booking.fields?.qrToken)
    );
    if (typeof qrToken === 'string' && qrToken.includes('.')) {
      const payload = JSON.parse(
        Buffer.from(qrToken.split('.')[0], 'base64url').toString('utf8')
      );
      check(
        'signed QR payload matches the booking and facility',
        payload.bookingId === reservation.bookingId &&
          payload.facilityId === 'matina-smash-courts' &&
          payload.exp > payload.nbf,
        JSON.stringify(payload)
      );
    }

    const wrongOwner = await callable('completeMockPayment', staff, {
      facilityId: 'matina-smash-courts',
      bookingId: reservation.bookingId,
    });
    check(
      'another user cannot complete someone else booking',
      callableFailed(wrongOwner),
      callableMessage(wrongOwner)
    );
  }

  // -------------------------------------------------------------------------
  // E-wallet proof, Storage rules and staff approval
  // -------------------------------------------------------------------------
  const ewalletReserved = await callable('reserveSlot', player, {
    facilityId: 'davao-pickleball-club',
    courtId: 'c1',
    date: tomorrow,
    startHour: 12,
    durationHours: 1,
    paymentMethod: 'ewallet',
  });
  const ewalletBookingId = ewalletReserved.body?.result?.bookingId;
  check(
    'reserveSlot creates an e-wallet booking',
    callableOk(ewalletReserved) && typeof ewalletBookingId === 'string',
    callableMessage(ewalletReserved)
  );

  if (ewalletBookingId) {
    const proofPath = `paymentProofs/davao-pickleball-club/${ewalletBookingId}/proof.jpg`;
    check(
      'owner uploads e-wallet proof to Storage',
      (await storageUpload(proofPath, player)) === 200
    );
    check(
      'player cannot upload proof for another booking',
      (await storageUpload(
        'paymentProofs/davao-pickleball-club/bk_review/forged.jpg',
        player
      )) === 403
    );
    check(
      'non-image proof upload is rejected',
      (await storageUpload(proofPath, player, 'text/plain')) === 403
    );

    const proof = await callable('submitPaymentProof', player, {
      facilityId: 'davao-pickleball-club',
      bookingId: ewalletBookingId,
      reference: 'GCASH-VERIFY',
      proofPath,
    });
    check('submitPaymentProof succeeds', callableOk(proof), callableMessage(proof));

    const reviewBooking = await firestoreJson(
      `venues/davao-pickleball-club/bookings/${ewalletBookingId}`,
      player
    );
    check(
      'proof submission moves the booking to review with no expiry',
      stringField(reviewBooking, 'status') === 'payment_review' &&
        stringField(reviewBooking, 'proofPath') === proofPath &&
        isNullField(reviewBooking, 'holdExpiresAt'),
      JSON.stringify(reviewBooking.fields?.status)
    );

    const reviewSlot = await firestoreJson(
      `venues/davao-pickleball-club/courts/c1/slots/${tomorrow}_12`,
      player
    );
    check(
      'review slot stays held with no expiry',
      stringField(reviewSlot, 'status') === 'held' &&
        isNullField(reviewSlot, 'holdExpiresAt'),
      JSON.stringify(reviewSlot.fields)
    );

    check(
      'player cannot read their own proof from Storage',
      (await storageDownload(proofPath, player)) === 403
    );
    check(
      'staff reads a proof in their club',
      (await storageDownload(proofPath, staff)) === 200
    );
    check(
      'proof upload is closed after review starts',
      (await storageUpload(proofPath, player)) === 403
    );

    const approve = await callable('approvePayment', staff, {
      facilityId: 'davao-pickleball-club',
      bookingId: ewalletBookingId,
    });
    check('staff approves e-wallet proof', callableOk(approve), callableMessage(approve));

    const approvedBooking = await firestoreJson(
      `venues/davao-pickleball-club/bookings/${ewalletBookingId}`,
      player
    );
    check(
      'approval verifies the booking and records the staff uid',
      stringField(approvedBooking, 'status') === 'verified' &&
        stringField(approvedBooking, 'verifiedBy') === 'staff-demo',
      JSON.stringify(approvedBooking.fields?.status)
    );

    const approvedSlot = await firestoreJson(
      `venues/davao-pickleball-club/courts/c1/slots/${tomorrow}_12`,
      player
    );
    check(
      'approval reserves the slot',
      stringField(approvedSlot, 'status') === 'reserved',
      JSON.stringify(approvedSlot.fields)
    );

    // Signed pass check-in: rules, trigger promotion and duplicate scans.
    const firstCheckInId = `${ewalletBookingId}_dev_a`;
    check(
      'a player cannot create a check-in',
      (
        await firestorePatch(
          'venues/davao-pickleball-club/checkIns/forbidden_player',
          player,
          checkInFields(
            ewalletBookingId,
            'player-demo',
            'dev_player',
            new Date()
          )
        )
      ).status === 403
    );
    check(
      'a check-in must be attributed to the scanning staff member',
      (
        await firestorePatch(
          `venues/davao-pickleball-club/checkIns/${ewalletBookingId}_forged`,
          staff,
          checkInFields(
            ewalletBookingId,
            'someone-else',
            'dev_forged',
            new Date()
          )
        )
      ).status === 403
    );

    const firstScanAt = new Date();
    const firstCheckIn = await firestorePatch(
      `venues/davao-pickleball-club/checkIns/${firstCheckInId}`,
      staff,
      checkInFields(ewalletBookingId, 'staff-demo', 'dev_a', firstScanAt)
    );
    check(
      'staff creates a check-in',
      firstCheckIn.status === 200,
      `status ${firstCheckIn.status}`
    );

    const promoted = await waitForBooking(
      staff,
      'davao-pickleball-club',
      ewalletBookingId,
      (doc) => stringField(doc, 'status') === 'checked_in'
    );
    check(
      'the check-in trigger promotes the earliest scan to checked_in',
      promoted !== null &&
        promoted.fields?.checkedInAt?.timestampValue !== undefined,
      promoted ? JSON.stringify(promoted.fields?.status) : 'timed out'
    );

    const validCheckIn = await waitForCheckIn(
      staff,
      'davao-pickleball-club',
      firstCheckInId,
      (doc) => stringField(doc, 'result') === 'valid'
    );
    check('the first scan is marked valid', validCheckIn !== null);

    const secondCheckInId = `${ewalletBookingId}_dev_b`;
    await firestorePatch(
      `venues/davao-pickleball-club/checkIns/${secondCheckInId}`,
      staff,
      checkInFields(
        ewalletBookingId,
        'staff-demo',
        'dev_b',
        new Date(Date.now() + 1000)
      )
    );
    const duplicate = await waitForCheckIn(
      staff,
      'davao-pickleball-club',
      secondCheckInId,
      (doc) => stringField(doc, 'result') === 'duplicate'
    );
    check(
      'a later scan of the same pass is marked duplicate',
      duplicate !== null
    );

    const rejectedCheckInId = 'bk_review_dev_x';
    await firestorePatch(
      `venues/davao-pickleball-club/checkIns/${rejectedCheckInId}`,
      staff,
      checkInFields('bk_review', 'staff-demo', 'dev_x', new Date())
    );
    const rejectedCheckIn = await waitForCheckIn(
      staff,
      'davao-pickleball-club',
      rejectedCheckInId,
      (doc) => stringField(doc, 'result') === 'rejected'
    );
    check(
      'a scan for an unverified booking is rejected',
      rejectedCheckIn !== null &&
        stringField(rejectedCheckIn, 'reason') === 'booking_payment_review',
      rejectedCheckIn ? JSON.stringify(rejectedCheckIn.fields) : 'timed out'
    );

    const tenantApprove = await callable('approvePayment', staff, {
      facilityId: 'matina-smash-courts',
      bookingId: 'bk_player_ewallet',
    });
    check(
      'staff cannot approve another club booking',
      callableFailed(tenantApprove),
      callableMessage(tenantApprove)
    );
  }

  // -------------------------------------------------------------------------
  // Reject flow returns the slot to a fresh e-wallet hold
  // -------------------------------------------------------------------------
  const rejectReserved = await callable('reserveSlot', player, {
    facilityId: 'davao-pickleball-club',
    courtId: 'c1',
    date: tomorrow,
    startHour: 13,
    durationHours: 1,
    paymentMethod: 'ewallet',
  });
  const rejectBookingId = rejectReserved.body?.result?.bookingId;
  check(
    'reserveSlot creates a second e-wallet booking',
    callableOk(rejectReserved) && typeof rejectBookingId === 'string',
    callableMessage(rejectReserved)
  );

  if (rejectBookingId) {
    const rejectProofPath = `paymentProofs/davao-pickleball-club/${rejectBookingId}/proof.jpg`;
    await storageUpload(rejectProofPath, player);
    const submitted = await callable('submitPaymentProof', player, {
      facilityId: 'davao-pickleball-club',
      bookingId: rejectBookingId,
      reference: 'GCASH-REJECT',
      proofPath: rejectProofPath,
    });
    check(
      'second proof submission succeeds',
      callableOk(submitted),
      callableMessage(submitted)
    );

    const reject = await callable('rejectPayment', staff, {
      facilityId: 'davao-pickleball-club',
      bookingId: rejectBookingId,
    });
    check('staff rejects e-wallet proof', callableOk(reject), callableMessage(reject));

    const rejectedBooking = await firestoreJson(
      `venues/davao-pickleball-club/bookings/${rejectBookingId}`,
      player
    );
    check(
      'rejection returns the booking to a fresh pending hold',
      stringField(rejectedBooking, 'status') === 'pending_payment' &&
        isNullField(rejectedBooking, 'paymentRef') &&
        isNullField(rejectedBooking, 'proofPath') &&
        rejectedBooking.fields?.holdExpiresAt?.timestampValue !== undefined,
      JSON.stringify(rejectedBooking.fields?.status)
    );

    const rejectedSlot = await firestoreJson(
      `venues/davao-pickleball-club/courts/c1/slots/${tomorrow}_13`,
      player
    );
    check(
      'rejection keeps the slot held for the new hold window',
      stringField(rejectedSlot, 'status') === 'held' &&
        rejectedSlot.fields?.holdExpiresAt?.timestampValue !== undefined,
      JSON.stringify(rejectedSlot.fields)
    );

    const doubleReject = await callable('rejectPayment', staff, {
      facilityId: 'davao-pickleball-club',
      bookingId: rejectBookingId,
    });
    check(
      'a pending booking cannot be rejected twice',
      callableFailed(doubleReject),
      callableMessage(doubleReject)
    );
  }

  // -------------------------------------------------------------------------
  // Cash check-in
  // -------------------------------------------------------------------------
  const cashCheckIn = await callable('verifyAndCheckIn', staff, {
    facilityId: 'davao-pickleball-club',
    bookingId: 'bk_cash',
  });
  check(
    'staff verifies and checks in a cash booking',
    callableOk(cashCheckIn),
    callableMessage(cashCheckIn)
  );

  const cashBooking = await firestoreJson(
    'venues/davao-pickleball-club/bookings/bk_cash',
    staff
  );
  check(
    'cash check-in sets checked_in and checkedInAt',
    stringField(cashBooking, 'status') === 'checked_in' &&
      cashBooking.fields?.checkedInAt?.timestampValue !== undefined,
    JSON.stringify(cashBooking.fields?.status)
  );

  for (const hour of [17, 18]) {
    const cashSlot = await firestoreJson(
      `venues/davao-pickleball-club/courts/c3/slots/${tomorrow}_${hour}`,
      staff
    );
    check(
      `cash check-in reserves slot ${hour}:00`,
      stringField(cashSlot, 'status') === 'reserved',
      JSON.stringify(cashSlot.fields)
    );
  }

  const playerCheckIn = await callable('verifyAndCheckIn', player, {
    facilityId: 'davao-pickleball-club',
    bookingId: 'bk_checked',
  });
  check(
    'a player cannot check in a cash booking',
    callableFailed(playerCheckIn),
    callableMessage(playerCheckIn)
  );

  // -------------------------------------------------------------------------
  // Open play capacity
  // -------------------------------------------------------------------------
  const fullJoin = await callable('joinOpenPlay', player, {
    facilityId: 'davao-pickleball-club',
    sessionId: 'op_beginner',
  });
  check(
    'full open-play session rejects a join',
    callableFailed(fullJoin),
    callableMessage(fullJoin)
  );

  const join = await callable('joinOpenPlay', player, {
    facilityId: 'matina-smash-courts',
    sessionId: 'op_weekend',
  });
  check('open-play join succeeds', callableOk(join), callableMessage(join));

  const joinedSession = await firestoreJson(
    'venues/matina-smash-courts/openPlaySessions/op_weekend',
    player
  );
  const joinedIds = arrayField(joinedSession, 'participantIds').map(
    (entry) => entry.stringValue
  );
  check(
    'joined session includes the player',
    joinedIds.includes('player-demo') && joinedIds.length === 9,
    JSON.stringify(joinedIds)
  );

  const leave = await callable('leaveOpenPlay', player, {
    facilityId: 'matina-smash-courts',
    sessionId: 'op_weekend',
  });
  check('open-play leave succeeds', callableOk(leave), callableMessage(leave));

  const leftSession = await firestoreJson(
    'venues/matina-smash-courts/openPlaySessions/op_weekend',
    player
  );
  const leftIds = arrayField(leftSession, 'participantIds').map(
    (entry) => entry.stringValue
  );
  check(
    'left session no longer includes the player',
    !leftIds.includes('player-demo') && leftIds.length === 8,
    JSON.stringify(leftIds)
  );

  const raceSessionId = 'op_race';
  const raceCreate = await firestorePatch(
    `venues/davao-pickleball-club/openPlaySessions/${raceSessionId}`,
    staff,
    {
      facilityId: { stringValue: 'davao-pickleball-club' },
      facilityName: { stringValue: 'Davao Pickleball Club' },
      title: { stringValue: 'Race Session' },
      skillTier: { stringValue: 'All Levels' },
      date: { stringValue: tomorrow },
      timeWindow: { stringValue: '1:00 PM – 2:00 PM' },
      entryFee: { integerValue: '100' },
      maxCapacity: { integerValue: '1' },
      participantIds: { arrayValue: { values: [] } },
      updatedAt: { timestampValue: new Date().toISOString() },
    }
  );
  check(
    'staff creates a one-seat race session',
    raceCreate.status === 200,
    `status ${raceCreate.status}`
  );

  if (raceCreate.status === 200) {
    const [playerRace, staffRace] = await Promise.all([
      callable('joinOpenPlay', player, {
        facilityId: 'davao-pickleball-club',
        sessionId: raceSessionId,
      }),
      callable('joinOpenPlay', staff, {
        facilityId: 'davao-pickleball-club',
        sessionId: raceSessionId,
      }),
    ]);
    const successes = [playerRace, staffRace].filter(callableOk).length;
    check(
      'simultaneous joins cannot overbook the last seat',
      successes === 1,
      `${callableMessage(playerRace)} / ${callableMessage(staffRace)}`
    );

    const raceSession = await firestoreJson(
      `venues/davao-pickleball-club/openPlaySessions/${raceSessionId}`,
      staff
    );
    const raceIds = arrayField(raceSession, 'participantIds').map(
      (entry) => entry.stringValue
    );
    check(
      'race session has exactly one participant',
      raceIds.length === 1,
      JSON.stringify(raceIds)
    );
  }

  console.log(`\n${passed} passed, ${failed} failed`);
  if (failed > 0) process.exitCode = 1;
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
