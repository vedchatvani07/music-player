/**
 * MELO Free 100/day Gmail OTP Relay (Google Apps Script)
 *
 * Setup:
 * 1. Open https://script.google.com -> New project.
 * 2. Paste this entire file into Code.gs.
 * 3. Open Project Settings -> Script Properties -> Add:
 *      MELO_RELAY_SECRET = <strong random hex secret>
 * 4. Click Deploy -> New deployment -> Web app:
 *      Execute as: Me
 *      Who has access: Anyone
 * 5. Copy the Web App URL into Wrangler secret GAS_MAIL_RELAY_URL and
 *    set the same MELO_RELAY_SECRET into Wrangler secret GAS_MAIL_RELAY_SECRET.
 */
function doPost(e) {
  try {
    var payload = JSON.parse((e && e.postData && e.postData.contents) || '{}');
    var expectedSecret = PropertiesService.getScriptProperties().getProperty('MELO_RELAY_SECRET');
    if (!expectedSecret || payload.secret !== expectedSecret) {
      return ContentService.createTextOutput(JSON.stringify({ ok: false, error: 'Unauthorized' }))
        .setMimeType(ContentService.MimeType.JSON);
    }

    var recipient = String(payload.to || '').trim();
    var otp = String(payload.otp || '').trim();
    var appName = String(payload.appName || 'MELO').trim();
    if (!recipient || !otp) {
      return ContentService.createTextOutput(JSON.stringify({ ok: false, error: 'Invalid input' }))
        .setMimeType(ContentService.MimeType.JSON);
    }

    var subject = appName + ' password reset code: ' + otp;
    var body =
      'Your ' + appName + ' verification code is: ' + otp + '\n\n' +
      'This code expires in 10 minutes. If you did not request this, you can safely ignore this email.';

    MailApp.sendEmail({
      to: recipient,
      subject: subject,
      body: body,
    });

    return ContentService.createTextOutput(JSON.stringify({ ok: true }))
      .setMimeType(ContentService.MimeType.JSON);
  } catch (err) {
    return ContentService.createTextOutput(JSON.stringify({ ok: false, error: String(err) }))
      .setMimeType(ContentService.MimeType.JSON);
  }
}
