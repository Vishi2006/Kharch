import NotificationEvent from '../models/NotificationEvent';
import PaymentAttempt from '../models/PaymentAttempt';
import Transaction from '../models/Transaction';
import ExpenseTitle from '../models/ExpenseTitle';
import Space from '../models/Space';
import MerchantMapping from '../models/MerchantMapping';

/**
 * Calculates string similarity between two names/VPAs
 */
function isCounterpartySimilar(name1, name2) {
  if (!name1 || !name2) return false;
  const clean1 = name1.toLowerCase().replace(/[^a-z0-9]/g, '');
  const clean2 = name2.toLowerCase().replace(/[^a-z0-9]/g, '');

  if (clean1.length === 0 || clean2.length === 0) return false;
  if (clean1.includes(clean2) || clean2.includes(clean1)) return true;

  // Simple token overlap
  const tokens1 = name1.toLowerCase().split(/\s+/).filter((t) => t.length > 2);
  const tokens2 = name2.toLowerCase().split(/\s+/).filter((t) => t.length > 2);
  const common = tokens1.filter((t) => tokens2.includes(t));
  return common.length > 0;
}

/**
 * Formats canonical title display name
 */
function formatDisplayName(str) {
  return str
    .split(' ')
    .filter(Boolean)
    .map((w) => w.charAt(0).toUpperCase() + w.slice(1).toLowerCase())
    .join(' ');
}

const CATEGORY_RULES = [
  { pattern: /swiggy|zomato|blinkit|zepto|instamart|dominos|pizza|restaurant|food|cafe|chai|tea|bakery/i, title: 'Food', importance: 'moderate' },
  { pattern: /bigbasket|dmart|grocery|groceries|reliance fresh|more supermarket|supermarket/i, title: 'Groceries', importance: 'essential' },
  { pattern: /uber|ola|rapido|metro|bus|train|irctc|flight|petrol|fuel|diesel|fastag|toll/i, title: 'Transportation', importance: 'essential' },
  { pattern: /amazon|flipkart|myntra|ajio|meesho|shopping|mall/i, title: 'Shopping', importance: 'moderate' },
  { pattern: /rent|landlord/i, title: 'Rent', importance: 'essential' },
  { pattern: /electricity|water bill|gas bill|broadband|wifi|recharge|bill|bescom|jio|airtel|vodafone|bsnl/i, title: 'Bills', importance: 'essential' },
  { pattern: /netflix|spotify|prime video|hotstar|youtube|subscription/i, title: 'Subscriptions', importance: 'low_value' },
  { pattern: /pharmacy|medical|hospital|clinic|doctor|medicine|apollo|pharmeasy/i, title: 'Healthcare', importance: 'essential' },
  { pattern: /salary|payroll|stipend/i, title: 'Salary', importance: 'moderate' },
  { pattern: /groww|zerodha|mutual fund|\bsip\b|nps|ppf|coin by zerodha|kuvera|indmoney|upstox/i, title: 'Mutual Funds', importance: 'moderate' },
];

function getEventText(event) {
  return `${event.counterparty || ''} ${event.rawText || ''}`;
}

function findCategoryRule(event) {
  const text = getEventText(event);
  return CATEGORY_RULES.find((rule) => rule.pattern.test(text));
}

function resolveAutoTitle(event, mapping) {
  if (mapping?.canonicalTitle) return mapping.canonicalTitle;
  const rule = findCategoryRule(event);
  const cp = (event.counterparty || '').trim();
  const isUsefulCp = cp.length > 1 && cp.toLowerCase() !== 'unknown counterparty';

  if (event.type === 'CREDIT' || event.txnKind === 'INCOME') {
    if (/salary|payroll|stipend/i.test(getEventText(event))) return 'Salary';
    return rule?.title || (isUsefulCp ? cp : 'Income');
  }
  if (event.txnKind === 'INVESTMENT') {
    return rule?.title || 'Investments';
  }
  if (rule) return rule.title;
  if (isUsefulCp) return cp;
  return event.sourceApp?.startsWith('sms:') ? 'Bank Transaction' : 'UPI Payment';
}

function resolveAutoImportance(event, mapping, preferredAttempt) {
  if (event.type === 'CREDIT' || event.txnKind === 'INCOME') return undefined;
  if (preferredAttempt?.importance) return preferredAttempt.importance;
  if (mapping?.importance) return mapping.importance;
  const rule = findCategoryRule(event);
  return rule?.importance || 'moderate';
}

function resolveTxType(event) {
  if (event.type === 'CREDIT' || event.txnKind === 'INCOME') return 'income';
  if (event.txnKind === 'INVESTMENT') return 'investment';
  return 'expense';
}

async function getOrCreateTitle(userId, spaceId, rawTitle) {
  const safeTitle = (rawTitle || 'UPI Payment').trim().slice(0, 60) || 'UPI Payment';
  const normalizedName = safeTitle.toLowerCase();
  let canonicalTitle = await ExpenseTitle.findOne({ spaceId, normalizedName });
  if (!canonicalTitle) {
    canonicalTitle = new ExpenseTitle({
      userId,
      spaceId,
      normalizedName,
      displayName: formatDisplayName(safeTitle),
    });
    await canonicalTitle.save();
  }
  return { canonicalTitle, displayTitle: safeTitle };
}

/**
 * Auto-logs a captured transaction into the default space. Deduplicates the
 * same payment arriving from both a UPI app notification and a bank SMS.
 */
async function autoLogEvent(event, { defaultSpace, mapping, preferredAttempt }) {
  if (!defaultSpace) return { matched: false, reason: 'No space available' };
  if (!event.amount || event.amount <= 0) {
    event.matchConfidence = 'LOW';
    await event.save();
    return { matched: false, reason: 'Invalid amount' };
  }

  const eventTime = new Date(event.timestamp).getTime();
  const dedupeWindowMs = 2 * 60 * 1000;
  const txType = resolveTxType(event);
  const txnKind =
    event.txnKind ||
    (event.type === 'CREDIT' ? 'INCOME' : event.type === 'DEBIT' ? 'EXPENSE' : 'EXPENSE');

  // If the same payment already created a transaction (e.g., UPI app + bank SMS),
  // link this event to that transaction instead of creating a duplicate.
  const existingTx = await Transaction.findOne({
    userId: event.userId,
    type: txType,
    amount: event.amount,
    date: {
      $gte: new Date(eventTime - dedupeWindowMs),
      $lte: new Date(eventTime + dedupeWindowMs),
    },
  }).sort({ createdAt: 1 });

  if (existingTx) {
    event.status = 'LINKED';
    event.matchConfidence = 'HIGH';
    event.linkedTransactionId = existingTx._id;
    if (preferredAttempt) {
      event.linkedPaymentAttemptId = preferredAttempt.paymentAttemptId;
      preferredAttempt.status = 'SUCCESS';
      preferredAttempt.linkedTransactionId = existingTx._id;
      await preferredAttempt.save();
    }
    await event.save();
    return { matched: true, confidence: 'HIGH', transactionId: existingTx._id, deduped: true };
  }

  const titleStr = (preferredAttempt?.title || preferredAttempt?.category || resolveAutoTitle(event, mapping));
  const importanceStr = resolveAutoImportance(event, mapping, preferredAttempt);
  const noteStr =
    preferredAttempt?.note ||
    `Auto-logged from ${event.sourceApp || 'payment alert'}${event.counterparty ? ` • ${event.counterparty}` : ''}`;

  const { canonicalTitle } = await getOrCreateTitle(
    event.userId,
    defaultSpace._id,
    titleStr
  );

  const transaction = new Transaction({
    userId: event.userId,
    spaceId: defaultSpace._id,
    type: txType,
    txnKind,
    amount: event.amount,
    titleId: canonicalTitle._id,
    importance: txType === 'expense' ? importanceStr || 'moderate' : undefined,
    date: event.timestamp,
    note: noteStr.trim(),
  });
  await transaction.save();

  event.status = 'LINKED';
  event.matchConfidence = 'HIGH';
  event.linkedTransactionId = transaction._id;
  if (preferredAttempt) {
    event.linkedPaymentAttemptId = preferredAttempt.paymentAttemptId;
    preferredAttempt.status = 'SUCCESS';
    preferredAttempt.linkedTransactionId = transaction._id;
    await preferredAttempt.save();
  }
  await event.save();

  // Auto-learn merchant mapping for future categorization.
  const keys = [
    (event.counterparty || '').toLowerCase().trim(),
    (preferredAttempt?.payeeVpa || '').toLowerCase().trim(),
    (preferredAttempt?.payeeName || '').toLowerCase().trim(),
  ].filter((k) => k && k !== 'unknown counterparty');

  for (const key of [...new Set(keys)]) {
    try {
      await MerchantMapping.findOneAndUpdate(
        { userId: event.userId, identifierKey: key },
        {
          $set: {
            canonicalTitle: titleStr,
            spaceId: defaultSpace._id,
            importance: txType === 'expense' ? importanceStr || 'moderate' : 'moderate',
            txnKind,
            lastUsedAt: new Date(),
          },
          $inc: { usageCount: 1 },
          $setOnInsert: { userId: event.userId, identifierKey: key },
        },
        { upsert: true, new: true }
      );
    } catch (_) {
      // Mapping is best-effort; never block transaction logging.
    }
  }

  return { matched: true, confidence: 'HIGH', transactionId: transaction._id, autoLogged: true };
}

function pickBestAttempt(event, candidateAttempts, excludeIds = new Set()) {
  const eventTime = new Date(event.timestamp).getTime();
  const windowMs = 5 * 60 * 1000;
  let bestAttempt = null;
  let bestScore = -1;

  for (const attempt of candidateAttempts) {
    if (excludeIds.has(attempt.paymentAttemptId)) continue;
    if (attempt.amount !== event.amount) continue;
    const attemptTime = new Date(attempt.initiatedAt).getTime();
    const diffMs = Math.abs(eventTime - attemptTime);
    if (diffMs > windowMs) continue;

    const cpMatch =
      isCounterpartySimilar(event.counterparty, attempt.payeeName) ||
      isCounterpartySimilar(event.counterparty, attempt.payeeVpa);

    let score = 0;
    if (diffMs <= 2 * 60 * 1000) score += 2;
    if (cpMatch) score += 3;
    score -= diffMs / windowMs;

    if (score > bestScore) {
      bestScore = score;
      bestAttempt = attempt;
    }
  }
  return bestAttempt;
}

/**
 * Runs matching engine on a single notification event and auto-logs it.
 */
async function processNotificationEvent(event) {
  if (event.status === 'LINKED' || event.status === 'DISMISSED') {
    return { matched: false, reason: 'Already resolved' };
  }

  const eventTime = new Date(event.timestamp).getTime();
  const windowMs = 5 * 60 * 1000;
  const minTime = new Date(eventTime - windowMs);
  const maxTime = new Date(eventTime + windowMs);

  const [candidateAttempts, defaultSpace] = await Promise.all([
    PaymentAttempt.find({
      userId: event.userId,
      status: { $in: ['PENDING', 'UNKNOWN', 'SUBMITTED'] },
      linkedTransactionId: { $exists: false },
      amount: event.amount,
      initiatedAt: { $gte: minTime, $lte: maxTime },
    }),
    Space.findOne({ userId: event.userId, isDefault: true }).then(
      (space) => space || Space.findOne({ userId: event.userId })
    ),
  ]);

  const preferredAttempt = pickBestAttempt(event, candidateAttempts);
  const cpKey = (event.counterparty || '').toLowerCase().trim();
  const mapping = cpKey
    ? await MerchantMapping.findOne({ userId: event.userId, identifierKey: cpKey }).lean()
    : null;

  return autoLogEvent(event, { defaultSpace, mapping, preferredAttempt });
}

/**
 * Batch matching engine: fetches candidate PaymentAttempts, MerchantMappings &
 * default space once, then auto-logs every notification event (no manual Inbox
 * conversion needed). Duplicate app+SMS alerts collapse into one transaction.
 */
async function processNotificationBatch(userId, events) {
  if (!Array.isArray(events) || events.length === 0) {
    return { autoMergedCount: 0, autoLoggedCount: 0 };
  }

  const timestamps = events.map((e) => new Date(e.timestamp).getTime());
  const windowMs = 5 * 60 * 1000;
  const minTime = new Date(Math.min(...timestamps) - windowMs);
  const maxTime = new Date(Math.max(...timestamps) + windowMs);

  const [candidateAttempts, mappings, defaultSpace] = await Promise.all([
    PaymentAttempt.find({
      userId,
      status: { $in: ['PENDING', 'UNKNOWN', 'SUBMITTED'] },
      linkedTransactionId: { $exists: false },
      initiatedAt: { $gte: minTime, $lte: maxTime },
    }),
    MerchantMapping.find({ userId }).lean(),
    Space.findOne({ userId, isDefault: true }).then(
      (space) => space || Space.findOne({ userId })
    ),
  ]);

  const mappingByKey = new Map();
  for (const m of mappings) {
    if (m.identifierKey) mappingByKey.set(m.identifierKey.toLowerCase().trim(), m);
  }

  let autoMergedCount = 0;
  let autoLoggedCount = 0;
  const usedAttemptIds = new Set();

  for (const event of events) {
    if (event.status === 'LINKED' || event.status === 'DISMISSED') continue;

    const preferredAttempt = pickBestAttempt(event, candidateAttempts, usedAttemptIds);
    if (preferredAttempt) usedAttemptIds.add(preferredAttempt.paymentAttemptId);

    const cpKey = (event.counterparty || '').toLowerCase().trim();
    const mapping = cpKey ? mappingByKey.get(cpKey) || null : null;

    try {
      const res = await autoLogEvent(event, {
        defaultSpace,
        mapping,
        preferredAttempt,
      });

      if (res.matched) {
        if (preferredAttempt) autoMergedCount++;
        if (res.autoLogged) autoLoggedCount++;
      }
    } catch (err) {
      console.error('Auto-log failed for notification event:', err.message);
    }
  }

  return { autoMergedCount, autoLoggedCount };
}

export {
  processNotificationEvent,
  processNotificationBatch,
  isCounterpartySimilar,
};
