import { NextResponse } from 'next/server';
import { connectDB } from '@/lib/mongodb';
import { getAuthenticatedUser, unauthorized } from '@/lib/auth';
import PaymentAttempt from '@/models/PaymentAttempt';
import NotificationEvent from '@/models/NotificationEvent';
import { processNotificationEvent } from '@/lib/matchingEngine';

export const dynamic = 'force-dynamic';

async function tryMatchOpenEvents(userId, amount) {
  try {
    const candidateEvents = await NotificationEvent.find({
      userId,
      status: 'UNMATCHED',
      amount,
    });
    for (const event of candidateEvents) {
      await processNotificationEvent(event);
    }
  } catch (err) {
    console.error('Error running matching on payment attempt:', err);
  }
}

export async function GET(request) {
  const auth = await getAuthenticatedUser(request);
  if (!auth) return unauthorized();

  await connectDB();

  try {
    const attempts = await PaymentAttempt.find({
      userId: auth.user._id,
      status: { $in: ['PENDING', 'UNKNOWN', 'SUBMITTED'] },
    }).sort({ initiatedAt: -1 });

    return NextResponse.json(attempts);
  } catch (error) {
    console.error('Error fetching payment attempts:', error);
    return NextResponse.json({ message: 'Server error' }, { status: 500 });
  }
}

export async function POST(request) {
  const auth = await getAuthenticatedUser(request);
  if (!auth) return unauthorized();

  await connectDB();

  try {
    const { paymentAttemptId, type, amount, payeeVpa, payeeName, initiatedAt, status, linkedTransactionId, category, title, importance, note } = await request.json();

    if (!paymentAttemptId || !amount) {
      return NextResponse.json({ message: 'paymentAttemptId and amount are required' }, { status: 400 });
    }

    const attempt = await PaymentAttempt.findOneAndUpdate(
      { paymentAttemptId },
      {
        userId: auth.user._id,
        type: type || 'expense',
        amount,
        payeeVpa,
        payeeName,
        category: category || undefined,
        title: title || undefined,
        importance: importance || 'moderate',
        note: note || '',
        initiatedAt: initiatedAt ? new Date(initiatedAt) : new Date(),
        status: status || 'PENDING',
        linkedTransactionId,
      },
      { new: true, upsert: true }
    );

    let finalAttempt = attempt;
    if (!linkedTransactionId) {
      await tryMatchOpenEvents(auth.user._id, amount);
      finalAttempt = await PaymentAttempt.findOne({ paymentAttemptId, userId: auth.user._id }) || attempt;
      if (finalAttempt && !finalAttempt.linkedTransactionId) {
        const baseTime = new Date(finalAttempt.initiatedAt || Date.now()).getTime();
        const recentTx = await Transaction.findOne({
          userId: auth.user._id,
          amount: finalAttempt.amount,
          type: finalAttempt.type || 'expense',
          date: {
            $gte: new Date(baseTime - 5 * 60 * 1000),
            $lte: new Date(baseTime + 10 * 60 * 1000),
          },
        }).sort({ createdAt: 1 });
        if (recentTx) {
          finalAttempt.status = 'SUCCESS';
          finalAttempt.linkedTransactionId = recentTx._id;
          await finalAttempt.save();
        }
      }
    }

    return NextResponse.json(finalAttempt);
  } catch (error) {
    console.error('Error saving payment attempt:', error);
    return NextResponse.json({ message: 'Server error' }, { status: 500 });
  }
}
